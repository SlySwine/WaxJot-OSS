#if !os(watchOS)
import Foundation

enum VoiceService: String, CaseIterable, Codable, Sendable {
    case transcribe = "GPT-Transcribe"
    case astra = "GPT-6.3 Astra"
    case offline = "On iPhone"

    /// Standard API rates as of Dec 2026. Astra transcript length varies.
    /// No notes, tax, reasoning, retries, caching, data tier or plan limits.
    func approximateCost(seconds: TimeInterval) -> Double {
        let hours = max(0, seconds) / 3600
        switch self {
        case .transcribe: return hours * 60 * 0.0045
        case .astra: return hours * (60 * 1200 * 8 + 3000 * 8 + 16000 * 40) / 1_000_000
        case .offline: return 0
        }
    }
}

enum NotesService: String, CaseIterable, Codable, Sendable {
    case plan = "ChatGPT plan"
    case project = "OpenAI API"
    case offline = "On iPhone"

    var provider: String {
        self == .offline ? "Apple Intelligence" : "GPT-6.3 Astra · " + rawValue
    }
}

/// The only copy of this value outside process memory is in the device Keychain.
/// A setup change issues a new ID so it cannot silently adopt earlier approvals.
struct ProcessingSetup: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    let id: UUID
    let voice: VoiceService
    let notes: NotesService
    let origin: URL?
    let pairingToken: String?
    let account: UUID?
    let siteID: UUID?
    let automaticSince: Date?
    let automaticAstraHours: Int?
    // Optional for existing Keychain entries. Absence means precisely the
    // two choices those entries authorized before selectors were introduced.
    private struct Selection: Codable, Sendable {
        let audio: ReasoningEffort
        let model: String
        let displayName: String?
        let effort: ReasoningEffort
    }
    private let selection: Selection?
    var audioEffort: ReasoningEffort { selection?.audio ?? .low }
    var notesModel: String { selection?.model ?? AstraTransport.model }
    var notesEffort: ReasoningEffort { selection?.effort ?? .medium }
    var notesModelName: String {
        selection?.displayName ?? (notesModel == AstraTransport.model ? "GPT-6.3 Astra" : notesModel)
    }
    var notesProvider: String {
        notes == .plan ? "\(notesModelName) · \(notes.rawValue)" : notes.provider
    }
    var audioDescription: String {
        voice == .astra ? "\(voice.rawValue) · \(audioEffort.label)" : voice.rawValue
    }
    var notesDescription: String {
        notes == .plan ? "\(notesProvider) · \(notesEffort.label)" : notesProvider
    }

    var description: String { "WaxJot processing preferences" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
    var automatic: Bool { automaticSince != nil }
    var usesRelay: Bool { voice != .offline || notes == .project }
    var remote: Bool { voice != .offline || notes != .offline }

    init(voice: VoiceService, notes: NotesService, origin: URL? = nil,
         pairingToken: String? = nil, account: UUID? = nil, automaticSince: Date? = nil, siteID: UUID? = nil,
         automaticAstraHours: Int? = nil, audioEffort: ReasoningEffort = .low,
         notesModel: String = AstraTransport.model, notesEffort: ReasoningEffort = .medium,
         notesDisplayName: String? = nil) {
        self.id = UUID()
        self.voice = voice
        self.notes = notes
        self.account = notes == .plan ? account : nil
        self.origin = voice != .offline || notes == .project ? origin : nil
        self.siteID = siteID
        self.pairingToken = self.origin == nil || siteID != nil ? nil : pairingToken
        self.automaticSince = automaticSince
        self.automaticAstraHours = voice != .offline && automaticSince != nil ? automaticAstraHours : nil
        selection = Selection(audio: voice == .astra ? audioEffort : .low, model: notesModel,
                              displayName: notesDisplayName, effort: notesEffort)
    }

    var valid: Bool {
        if let automaticAstraHours, !(1...744).contains(automaticAstraHours) { return false }
        guard AstraTransport.validModelID(notesModel), ReasoningEffort.audioChoices.contains(audioEffort),
              audioEffort == .low || (siteID != nil && voice == .astra) else { return false }
        if siteID != nil {
            guard voice != .offline, notes == .plan, pairingToken == nil, let origin else { return false }
            return AstraTransport.isValidSite(origin)
        }
        if notes == .plan && account == nil { return false }
        if usesRelay {
            guard let origin, let pairingToken, AstraTransport.isValidRelay(origin),
                  AstraTransport.isValidPairingToken(pairingToken) else { return false }
        }
        return true
    }

    /// Revocation copies only the saved connection. An editor's unfinished
    /// changes cannot gain approval, and existing jobs cannot reuse this ID.
    func requiringConfirmation() -> Self? {
        guard remote, automatic else { return nil }
        return Self(voice: voice, notes: notes, origin: origin, pairingToken: pairingToken,
                    account: account, siteID: siteID, audioEffort: audioEffort, notesModel: notesModel,
                    notesEffort: notesEffort, notesDisplayName: selection?.displayName)
    }

    /// A private Site replaces all previous remote routes. A legacy relay
    /// has no Site ID, so it may run only when no private Site is paired.
    func matchesRoute(pairedID: UUID?, pairedOrigin: URL?) -> Bool {
        if let siteID {
            return siteID == pairedID && origin != nil && origin == pairedOrigin
        }
        return !remote || (pairedID == nil && pairedOrigin == nil)
    }

    /// Scheduling alone never grants permission. Recheck both the saved
    /// routing decision and the signed-in account each time iOS wakes us.
    func mayProcessOffscreen(_ meeting: Meeting, activeAccount: UUID?) -> Bool {
        guard permits(meeting), let work = meeting.workToResume else { return false }
        if notes == .plan, let account, account != activeAccount { return false }
        if work == .notes {
            guard !meeting.transcript.isEmpty, meeting.remoteJob?.source == nil else { return false }
            return notes == .project || (notes == .plan && account != nil)
        }
        return voice != .offline && meeting.transcript.isEmpty && !meeting.audioRetired && !meeting.candidates.isEmpty
    }

    func permits(_ meeting: Meeting) -> Bool {
        guard !WatchIntentWindow.isLocalFixture(meeting.id) else { return false }

        guard valid, !meeting.sample, meeting.workToResume != nil else { return false }
        if !remote { return meeting.remoteJob == nil }
        return meeting.canStartCloudJob(setup: id, since: automaticSince)
    }
}
#endif
