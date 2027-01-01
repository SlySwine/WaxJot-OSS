import Combine
import Foundation

/// A caller may retain activeID with a specific approval. It is a local,
/// opaque session handle. Switching, signing out or signing in changes it.
/// Never persist the bearer returned by accessToken(for:).
@MainActor
final class ChatGPTAccount: ObservableObject {
    nonisolated static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    #if os(iOS)
    static let shared = ChatGPTAccount(storage: ChatGPTKeychain(), service: .live) {
        try await $0.openBrowser()
    }
    #endif

    struct Option: Identifiable, ChatGPTPrivateValue {
        let id: UUID
        let label: String
        let signedIn: Bool
        let selected: Bool
    }

    @Published private(set) var activeID: UUID?
    @Published private(set) var activeLabel: String?
    @Published private(set) var canUsePlan = false
    @Published private(set) var models: [ChatGPTPlanModel] = []
    @Published private(set) var options: [Option] = []
    @Published private(set) var needsPermission = false
    @Published private(set) var needsAccessCheck = false
    @Published private(set) var progress: String?
    @Published private(set) var message: String?
    @Published private(set) var showWelcome = false
    @Published private(set) var storageUnavailable = false

    private var device: ChatGPTDevice?
    private let storage: any ChatGPTStorage
    private let service: ChatGPTService
    private let authorize: @MainActor (ChatGPTLogin) async throws -> ChatGPTCode
    private static let accessMessage = "You’re still signed in. Check ChatGPT access before using Notes & Ask."
    private var accessRevision = 0
    private var resolution: (id: UUID, revision: Int, admitted: Bool, task: Task<String, Error>)?

    init(storage: any ChatGPTStorage, service: ChatGPTService,
         authorize: @escaping @MainActor (ChatGPTLogin) async throws -> ChatGPTCode) {
        self.storage = storage
        self.service = service
        self.authorize = authorize
        reload()
    }

    func reload() {
        guard progress == nil else { return }
        message = nil
        do {
            guard let data = try storage.read() else {
                publish(nil)
                return
            }
            var device = try JSONDecoder().decode(ChatGPTDevice.self, from: data)
            let expired = device.profiles.filter { $0.grant?.renewable == false }.map(\.id)
            let needsSignIn = expired.contains { $0 == device.selected }
            expired.forEach { device.clear($0) }
            if let pending = device.signingOut {
                device.clear(pending)
                device.signingOut = nil
                try save(device)
                message = Self.revokeWarning
            } else if !expired.isEmpty {
                try save(device)
                if needsSignIn { message = ChatGPTSignInError.disconnected.localizedDescription }
            } else {
                publish(device)
            }
            if needsAccessCheck, message == nil { message = Self.accessMessage }
        } catch { storageFailure() }
    }

    private func publish(_ updated: ChatGPTDevice?) {
        device = updated
        storageUnavailable = false
        let profile = updated?.active
        let grant = profile?.grant
        let session = grant == nil ? nil : updated?.session
        if activeID != session { activeID = session }
        activeLabel = profile?.label
        if session != nil, let grant, grant.permitted, grant.renewable {
            models = grant.availableModels
        } else {
            models = []
        }
        needsPermission = grant?.permitted == false
        needsAccessCheck = session != nil && grant?.permitted == true && grant?.listedModels?.isEmpty == true
        canUsePlan = !models.isEmpty
        options = (updated?.profiles ?? []).map {
            Option(id: $0.id, label: $0.label, signedIn: $0.grant != nil, selected: updated?.selected == $0.id)
        }
        showWelcome = canUsePlan && profile?.welcomed == false
    }

    private func save(_ updated: ChatGPTDevice) throws {
        do {
            try storage.write(JSONEncoder().encode(updated))
            publish(updated)
        } catch {
            storageFailure()
            throw ChatGPTSignInError.storage
        }
    }

    private func storageFailure() {
        publish(nil)
        storageUnavailable = true
        message = ChatGPTSignInError.storage.localizedDescription
    }

    func acknowledgeWelcome() {
        guard var next = device, let index = next.profiles.firstIndex(where: { $0.id == next.selected }) else { return }
        next.profiles[index].welcomed = true
        try? save(next)
    }

    func signIn(_ selected: UUID? = nil, consent: Bool = false) async {
        guard progress == nil, !storageUnavailable else { return }
        progress = "Connecting to ChatGPT…"
        message = nil
        defer { progress = nil }
        do {
            if device == nil {
                // The installation ID is durable before opening the browser.
                try save(ChatGPTDevice(host: "urn:uuid:" + UUID().uuidString.lowercased()))
            }
            guard let device else { throw ChatGPTSignInError.storage }
            let saved = device.profiles.first { $0.id == selected }
            guard selected == nil || saved != nil else { throw ChatGPTSignInError.identity }
            var client = saved?.client
            // A consumed/expired authorization code gets one fresh interaction.
            // Never exchange the same code twice or register a second client.
            for attempt in 0...1 {
                let login = try ChatGPTLogin(host: device.host, client: client, idHint: saved?.grant?.idToken,
                                             consent: consent && attempt == 0)
                let code = try await authorize(login)
                try Task.checkCancellation()
                guard client == nil || client == code.client else { throw ChatGPTSignInError.identity }
                do {
                    let (identity, grant) = try await service.exchange(code, login: login, expectedSubject: saved?.subject)
                    try Task.checkCancellation()
                    try activate(code.client, identity: identity, grant: grant)
                    if grant.permitted, let id = activeID {
                        progress = "Checking model access…"
                        _ = try await updateCatalog(for: id)
                    }
                    return
                } catch ChatGPTSignInError.invalidGrant where attempt == 0 {
                    client = code.client
                }
            }
        } catch is CancellationError { return }
        catch { explain(error) }
    }

    private func activate(_ client: String, identity: ChatGPTIdentity, grant: ChatGPTGrant) throws {
        guard var next = device else { throw ChatGPTSignInError.storage }
        let index = next.profiles.firstIndex { $0.client == client }
        if let index {
            guard next.profiles[index].subject == identity.sub else { throw ChatGPTSignInError.identity }
            next.profiles[index].grant = grant
            if let email = identity.email { next.profiles[index].email = email }
            next.selected = next.profiles[index].id
        } else {
            let number = (next.profiles.map(\.number).max() ?? 0) + 1
            let item = ChatGPTRegistration(id: UUID(), number: number, client: client, subject: identity.sub,
                                           email: identity.email, grant: grant)
            next.profiles.append(item)
            next.selected = item.id
        }
        next.session = UUID()
        try save(next)
    }

    func accessToken(for accountID: UUID) async throws -> String {
        try Task.checkCancellation()
        guard activeID == accountID, let grant = device?.active?.grant else { throw ChatGPTSignInError.disconnected }
        guard grant.permitted else { throw ChatGPTSignInError.noPermission }
        if let pending = resolution, pending.id == accountID {
            guard pending.admitted, pending.revision == accessRevision else { throw ChatGPTSignInError.noModel }
            let token = try await pending.task.value
            try Task.checkCancellation()
            guard activeID == accountID else { throw ChatGPTSignInError.disconnected }
            guard canUsePlan, pending.revision == accessRevision else { throw ChatGPTSignInError.noModel }
            return token
        }
        guard !grant.availableModels.isEmpty else { throw ChatGPTSignInError.noModel }
        guard progress == nil else { throw ChatGPTSignInError.busy }
        if !mustRefresh(grant) { return grant.access }
        return try await resolve(for: accountID)
    }

    func checkModel() async {
        guard let id = activeID, progress == nil else { return }
        _ = try? await resolve(for: id)
    }

    /// Refresh once when an existing build 10 user opens the model picker.
    /// A settings visit never authorizes processing or sends any meeting content.
    func refreshLegacyCatalogIfNeeded() async {
        guard let grant = device?.active?.grant, grant.permitted, grant.listedModels == nil else { return }
        await checkModel()
    }

    func supports(model: String, effort: ReasoningEffort) -> Bool {
        canUsePlan && models.contains { $0.slug == model && $0.efforts.contains(effort) }
    }

    private func mustRefresh(_ grant: ChatGPTGrant) -> Bool {
        if grant.expires.timeIntervalSinceNow <= 0 { return true }
        return grant.expires.timeIntervalSinceNow < 120 && grant.refresh != nil && (grant.refreshAfter ?? .distantPast).timeIntervalSinceNow <= 0
    }

    /// Only one task can spend a rotating refresh token, even if multiple
    /// approved notes become ready together. Individual callers can cancel.
    private func resolve(for id: UUID) async throws -> String {
        progress = "Checking ChatGPT access…"
        message = nil
        let revision = accessRevision
        let task = Task { @MainActor in
            guard let profile = device?.active, let current = profile.grant, activeID == id else {
                throw ChatGPTSignInError.disconnected
            }
            if mustRefresh(current) {
                let renewed = try await service.refresh(current, client: profile.client, subject: profile.subject)
                // Save the replacement even if another in-flight request lost
                // access. The old rotating token cannot be spent a second time.
                try replace(renewed, for: id)
            }
            guard revision == accessRevision else { throw CancellationError() }
            return try await updateCatalog(for: id)
        }
        resolution = (id, revision, canUsePlan, task)
        defer {
            resolution = nil
            progress = nil
        }
        do {
            let token = try await task.value
            try Task.checkCancellation()
            guard activeID == id else { throw ChatGPTSignInError.disconnected }
            guard canUsePlan, revision == accessRevision else { throw CancellationError() }
            return token
        } catch {
            if activeID == id { explain(error) }
            throw error
        }
    }

    private func replace(_ grant: ChatGPTGrant, for id: UUID) throws {
        guard var next = device, next.session == id,
              let index = next.profiles.firstIndex(where: { $0.id == next.selected }) else {
            throw ChatGPTSignInError.disconnected
        }
        next.profiles[index].grant = grant
        try save(next)
    }

    private func updateCatalog(for id: UUID) async throws -> String {
        guard activeID == id, var grant = device?.active?.grant else { throw ChatGPTSignInError.disconnected }
        let revision = accessRevision
        do {
            grant.listedModels = try await service.listedModels(for: grant)
            guard revision == accessRevision else { throw CancellationError() }
            grant.listedModel = nil
        } catch {
            // A permission error fails closed. A temporary outage does not
            // erase a still-valid token or its last confirmed catalog.
            if let error = error as? ChatGPTSignInError, [.restricted, .noPermission].contains(error) {
                grant.listedModel = nil
                grant.listedModels = []
                try replace(grant, for: id)
            }
            throw error
        }
        try replace(grant, for: id)
        guard !grant.availableModels.isEmpty else { throw ChatGPTSignInError.noModel }
        return grant.access
    }

    private func explain(_ error: Error) {
        if error is CancellationError { return }
        let failure = error as? ChatGPTSignInError ?? .unavailable
        if (.invalidGrant == failure || .disconnected == failure), resolution != nil, let id = activeID {
            requireSignIn(for: id)
            return
        }
        message = failure == .noPermission && needsAccessCheck ? Self.accessMessage : failure.localizedDescription
    }

    /// A plan request was refused admission. Preserve this exact registration
    /// and grant, but discard its model approvals, even across app restarts.
    func requireAccessCheck(for accountID: UUID) {
        guard activeID == accountID, var grant = device?.active?.grant else { return }
        accessRevision &+= 1
        grant.listedModel = nil
        grant.listedModels = []
        do {
            try replace(grant, for: accountID)
            message = Self.accessMessage
        } catch { return } // A Keychain failure already disabled this account.
    }

    /// Only for a confirmed disconnection or terminal refresh error.
    func requireSignIn(for accountID: UUID) {
        guard var next = device, next.session == accountID, let id = next.selected else { return }
        next.clear(id)
        do {
            try save(next)
            message = ChatGPTSignInError.disconnected.localizedDescription
        } catch { return }
    }

    private static let revokeWarning =
        "Signed out here. OpenAI didn’t confirm remote sign-out. Disconnect WaxJot in ChatGPT settings."

    func signOut(_ registration: UUID) async {
        guard progress == nil, var next = device, let profile = next.profiles.first(where: { $0.id == registration }),
              let grant = profile.grant else { return }
        progress = "Signing out…"
        message = nil
        defer { progress = nil }
        // First block use of this account, including after an interrupted sign-out.
        if next.selected == registration {
            next.selected = nil
            next.session = nil
        }
        next.signingOut = registration
        do {
            try save(next)
            var confirmed = false
            if let refresh = grant.refresh {
                confirmed = await service.revoke(refresh, client: profile.client)
            }
            guard var final = device else { throw ChatGPTSignInError.storage }
            final.clear(registration)
            final.signingOut = nil
            try save(final)
            if !confirmed { message = Self.revokeWarning }
        } catch { explain(error) }
    }

    func forget(_ registration: UUID) {
        guard progress == nil, var next = device else { return }
        next.profiles.removeAll { $0.id == registration && $0.grant == nil }
        try? save(next)
    }
}
