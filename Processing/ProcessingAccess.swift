import Combine
import Foundation
import Security
import UIKit

enum ProcessingAccessError: LocalizedError {
    case missing, plan, pairing, site, storage, locked, paused
    var errorDescription: String? {
        switch self {
        case .missing: "Choose how to transcribe in Settings. Voice memos expire after 30 days unless you keep them."
        case .plan: "In Settings, open ChatGPT account and check access. Then review your model and reasoning in Transcription & notes."
        case .pairing: "Enter the HTTPS address and WaxJot pairing code from your private relay."
        case .site: "Check your private WaxJot Site pairing before sending a recording."
        case .storage: "Couldn’t access your settings in Keychain. Unlock your iPhone and try again."
        case .locked: "Processing is waiting for access to Keychain. Unlock your iPhone to retry."
        case .paused: "Processing is paused. WaxJot couldn’t save your manual settings. Unlock your iPhone and review the connection before sending another meeting."
        }
    }
}

/// Avoid reviving an approval from a past installation if Keychain survives
/// app removal. The install marker alone cannot authorize a single request.
enum ProcessingAccess {
    private static let marker = "waxjot.processing.install.v1"
    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: (Bundle.main.bundleIdentifier ?? "org.waxjot.recorder") + ".private-processing.v1",
            kSecAttrAccount: "approved-service",
            kSecAttrSynchronizable: false
        ]
    }

    static func clearApprovalMarker() {
        UserDefaults.standard.removeObject(forKey: marker)
    }

    static func load() throws -> ProcessingSetup? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-WaxJotOfflineTest") {
            return ProcessingSetup(voice: .offline, notes: .offline)
        }
        #endif
        guard let markerID = UserDefaults.standard.string(forKey: marker) else { return nil }
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &value)
        if result == errSecInteractionNotAllowed || result == errSecNotAvailable { throw ProcessingAccessError.locked }
        guard result == errSecSuccess, let data = value as? Data,
              let setup = try? JSONDecoder().decode(ProcessingSetup.self, from: data),
              setup.id.uuidString == markerID, setup.valid else { throw ProcessingAccessError.storage }
        return setup
    }

    static func save(_ setup: ProcessingSetup?) throws {
        guard let setup else {
            clearApprovalMarker()
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ProcessingAccessError.storage }
            return
        }
        guard setup.valid else { throw ProcessingAccessError.pairing }
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(setup),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ProcessingAccessError.storage }
        UserDefaults.standard.set(setup.id.uuidString, forKey: marker)
    }
}

extension RecorderStore {
    private func verifyRoute(_ setup: ProcessingSetup?) throws {
        guard let setup else { return }
        guard setup.matchesRoute(pairedID: pairedSite?.id, pairedOrigin: pairedSite?.origin)
        else { throw ProcessingAccessError.site }
    }

    func loadProcessingAccess() {
        accountObservation = nil
        if message == ProcessingAccessError.locked.localizedDescription { message = nil }
        let chat = ChatGPTAccount.shared
        if chat.storageUnavailable || verifySetupOnUnlock { chat.reload() }
        verifySetupOnUnlock = false
        processingAccessUnavailable = false
        do {
            pairedSite = try PairedSite.load()
            let saved = try ProcessingAccess.load()
            try verifyRoute(saved)
            processingSetup = saved
            // A defaults marker can be unavailable before first unlock. A
            // missing marker never authorizes use of a surviving Keychain item.
            if !UIApplication.shared.isProtectedDataAvailable {
                verifySetupOnUnlock = saved == nil || (saved?.account != nil && chat.activeID == nil)
            }
            if saved?.account != nil && chat.storageUnavailable {
                throw ProcessingAccessError.locked
            }
        } catch ProcessingAccessError.locked {
            processingSetup = nil
            processingAccessUnavailable = true
            message = ProcessingAccessError.locked.localizedDescription
        } catch {
            processingSetup = nil
            message = error.localizedDescription
        }
        // Changes to the plan in Settings also stop in-flight work for it.
        accountObservation = ChatGPTAccount.shared.$activeID.dropFirst().sink { [weak self] id in
            guard let self, let setup = self.processingSetup, setup.notes == .plan, setup.account != nil, setup.account != id else { return }
            self.cancelApprovedJobs()
            self.objectWillChange.send()
        }
    }

    /// A narrower approval never needs a server, plan catalog or editor draft.
    /// Rotate the ID before cancelling work so an old job cannot resume even
    /// if its library update fails or the app exits during cancellation.
    func turnOffAutomaticProcessing() throws {
        guard let manual = processingSetup?.requiringConfirmation() else { return }
        do { try ProcessingAccess.save(manual) }
        catch {
            // A surviving automatic Keychain entry must not be used on launch.
            ProcessingAccess.clearApprovalMarker()
            processingSetup = nil
            cancelApprovedJobs()
            throw ProcessingAccessError.paused
        }
        processingSetup = manual
        cancelApprovedJobs(reason: "Automatic processing is off. Review this meeting before sending it.")
    }

    func changeProcessing(_ setup: ProcessingSetup?) throws {
        try verifyRoute(setup)
        if let setup, setup.notes == .plan {
            try verifyPlan(setup)
        }
        if setup == nil {
            cancelApprovedJobs()
            processingSetup = nil
        }
        try ProcessingAccess.save(setup)
        processingAccessUnavailable = false
        verifySetupOnUnlock = false
        if setup != nil {
            cancelApprovedJobs()
            processingSetup = setup
        }
    }

    func forgetSite() throws {
        // A rejected pre-upgrade relay setup can still be in Keychain even
        // when nothing is active. Forgetting the Site must never revive it.
        if processingSetup?.remote != false { try changeProcessing(nil) }
        pairedSite = nil
        try PairedSite.disconnect()
    }

    private func cancelApprovedJobs(reason: String = "Processing paused. Confirm the new settings before retrying.") {
        for task in processing.values { task.cancel() }
        backlog.removeAll()
        phoneWork.request(.none)
        let ids = Set(meetings.filter { $0.workToResume != nil }.map(\.id))
        guard !ids.isEmpty else { return }
        commit { index in
            for i in index.meetings.indices where ids.contains(index.meetings[i].id) {
                index.meetings[i].pendingWork = nil
                index.meetings[i].status = reason
            }
        }
    }

    func verifyPlan(_ setup: ProcessingSetup) throws {
        // A paired owner can explicitly transcribe before joining a plan.
        // Such a setup has no permission to send text to any account.
        if setup.siteID != nil && setup.account == nil { return }
        if setup.notes == .plan {
            let chat = ChatGPTAccount.shared
            guard chat.canUsePlan, chat.activeID == setup.account, setup.account != nil,
                  chat.supports(model: setup.notesModel, effort: setup.notesEffort) else {
                throw ProcessingAccessError.plan
            }
        }
    }

    func requireSetup(_ id: UUID) throws -> ProcessingSetup {
        try Task.checkCancellation()
        guard !blocked, !processingAccessUnavailable else { throw ProcessingAccessError.locked }
        guard let setup = processingSetup, setup.id == id else { throw ProcessingAccessError.missing }
        try verifyRoute(setup)
        try verifyPlan(setup)
        return setup
    }

    func relay(_ setup: ProcessingSetup) throws -> AstraTransport {
        _ = try requireSetup(setup.id)
        if let site = setup.siteID {
            guard setup.valid, let pairedSite, pairedSite.id == site, setup.origin == pairedSite.origin else {
                throw ProcessingAccessError.site
            }
            return try pairedSite.transport(audioEffort: setup.audioEffort, transcribe: setup.voice == .transcribe)
        }
        guard let url = setup.origin, let code = setup.pairingToken, setup.valid else {
            throw ProcessingAccessError.pairing
        }
        return AstraTransport(relay: url, pairingToken: code)
    }

    func textClient(_ setup: ProcessingSetup) async throws -> AstraTransport {
        _ = try requireSetup(setup.id)
        switch setup.notes {
        case .offline: throw ProcessingAccessError.missing
        case .project: return try relay(setup)
        case .plan:
            guard let id = setup.account else { throw ProcessingAccessError.plan }
            let token = try await ChatGPTAccount.shared.accessToken(for: id)
            _ = try requireSetup(setup.id)
            return AstraTransport(chatGPTToken: token, model: setup.notesModel, effort: setup.notesEffort)
        }
    }
}
