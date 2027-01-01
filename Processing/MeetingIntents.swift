import AppIntents
import Foundation
import Security
import UIKit

/// The only entry point that authorizes a transfer is the iPhone's explicit share action.
/// Intents can't enumerate meetings, supply a meeting identifier or choose a file.
@MainActor
enum MeetingShortcutBridge {
    private struct Failure: LocalizedError, CustomLocalizedStringResourceConvertible {
        let localizedStringResource: LocalizedStringResource
        var errorDescription: String? { String(localized: localizedStringResource) }
        init(_ message: LocalizedStringResource) { localizedStringResource = message }
        static let unavailable = Failure("No matching approval. Start again from the meeting in WaxJot.")
    }

    @MainActor
    private struct Approval {
        let token: String
        let deadline: ContinuousClock.Instant
        let id: UUID
        let track: UUID?
        let transcript: [Quote]
        let read: @MainActor () -> Meeting?
        let save: @MainActor (String) throws -> Void
        var exported = false

        var stillMatches: Bool {
            guard let current = read(), current.id == id, !current.sample,
                  (current.shortcutDraft ?? "").isEmpty else { return false }
            return current.sourceTrackID == track && current.transcript == transcript
        }
    }

    private static var pending: Approval?
    private static var expiry: Task<Void, Never>?

    /// Call only after "Share transcript once". The save closure must change only the
    /// draft on the latest meeting. Opening Shortcuts doesn't guarantee the action ran.
    static func start(
        _ meeting: Meeting,
        read: @escaping @MainActor () -> Meeting?,
        save: @escaping @MainActor (String) throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { throw Failure.unavailable }
        guard !meeting.sample, meeting.transcript.contains(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw Failure("Open a saved meeting with a transcript first.") }
        guard (meeting.shortcutDraft ?? "").isEmpty else {
            throw Failure("Review and discard the existing draft before requesting another.")
        }

        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Failure("Couldn't create a private ticket. Try again.")
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: "WaxJot Draft"),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: token)
        ]
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let approval = Approval(token: token, deadline: deadline, id: meeting.id,
                                track: meeting.sourceTrackID, transcript: meeting.transcript,
                                read: read, save: save)
        guard let url = components.url, approval.stillMatches else { throw Failure.unavailable }
        revoke()
        pending = approval
        expiry = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            if pending?.token == token { revoke() }
        }
        guard await UIApplication.shared.open(url, options: [:]) else {
            if pending?.token == token { revoke() }
            throw Failure("Couldn't open Shortcuts. Make sure the Shortcuts app is installed.")
        }
    }

    static func cancel(for id: UUID) {
        if pending?.id == id { revoke() }
    }

    private static func revoke() {
        pending = nil
        expiry?.cancel()
        expiry = nil
    }

    /// Check the deadline even after suspension, when the cleanup task may not have run.
    private static func approved(_ ticket: String, exported: Bool) throws -> Approval {
        guard let approval = pending, approval.token == ticket, approval.exported == exported
        else { throw Failure.unavailable }
        guard ContinuousClock.now < approval.deadline, UIApplication.shared.isProtectedDataAvailable,
              approval.stillMatches else {
            revoke()
            throw Failure.unavailable
        }
        return approval
    }

    fileprivate static func takeTranscript(ticket: String) throws -> String {
        let approval = try approved(ticket, exported: false)
        var result = ""
        for line in approval.transcript {
            guard line.offset.isFinite, line.offset >= 0, line.offset < Double(Int32.max) else {
                revoke()
                throw Failure("Check the timestamps in this transcript and try again.")
            }
            let seconds = Int(line.offset)
            let time = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            if !result.isEmpty { result.append("\n") }
            result += "[\(time)] \(line.text)"
        }
        pending?.exported = true
        return result
    }

    fileprivate static func acceptDraft(ticket: String, draft: String) throws {
        let approval = try approved(ticket, exported: true)
        revoke() // Consume before invoking app code, including on validation or storage failure.
        guard draft.utf8.count <= 32_768 else { throw Failure("Ask for a shorter draft and try again.") }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\0"), !text.lowercased().contains(ticket) else {
            throw Failure("Check that the Draft field uses the model's text response.")
        }
        do { try approval.save(text) }
        catch { throw Failure("Couldn't save the draft. Check the meeting in WaxJot.") }
    }
}

struct GetApprovedTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Approved Transcript"
    static let description: IntentDescription? = IntentDescription(
        "Use Shortcut Input as the ticket to read the transcript once after sharing from WaxJot.",
        resultValueName: "Approved Transcript"
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Ticket") var ticket: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try Task.checkCancellation()
        return .result(value: try MeetingShortcutBridge.takeTranscript(ticket: ticket))
    }
}

struct SaveMeetingDraftIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Meeting Draft"
    static let description: IntentDescription? = IntentDescription(
        "Save the model's response with the original Shortcut Input ticket."
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Ticket") var ticket: String
    @Parameter(title: "Draft") var draft: String

    @MainActor
    func perform() async throws -> some IntentResult {
        try Task.checkCancellation()
        try MeetingShortcutBridge.acceptDraft(ticket: ticket, draft: draft)
        return .result()
    }
}
