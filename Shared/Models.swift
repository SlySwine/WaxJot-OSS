import Foundation

enum Mic: String, Codable, Sendable, CaseIterable {
    case watch = "Watch"
    case phone = "iPhone"
}

struct RecordingTrack: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let mic: Mic
    let started: Date
    var duration: TimeInterval
    var fileName: String
    /// Local-only pointer to the unmodified source of a repaired track.
    var originalID: UUID? = nil
    /// nil until decoded locally. Only a complete stream of exact zeros is silent.
    var noSignal: Bool? = nil
}

struct Quote: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var offset: TimeInterval
    var text: String
    var speaker: String? = nil
    var originalText: String? = nil
}

struct NoteItem: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var text: String
    var offset: TimeInterval? = nil
    var owner: String? = nil
    var due: String? = nil
    var done: Bool = false
}

struct MeetingNotes: Codable, Equatable, Sendable {
    var summary = ""
    var decisions: [NoteItem] = []
    var tasks: [NoteItem] = []
    var questions: [String] = []
    // Optional for libraries and backups made before summary citations.
    var summarySources: [TimeInterval]? = nil
    var questionSources: [TimeInterval?]? = nil
    var topics: [NoteItem]? = nil

    func sourceForQuestion(at index: Int) -> TimeInterval? {
        guard let questionSources, questionSources.count == questions.count,
              questionSources.indices.contains(index) else { return nil }
        return questionSources[index]
    }

    mutating func clearCitation(at offset: TimeInterval) {
        if let summarySources {
            let keep = summarySources.filter { $0 != offset }
            self.summarySources = keep.isEmpty ? nil : keep
        }
        if let questionSources {
            let keep = questionSources.map { $0 == offset ? nil : $0 }
            self.questionSources = keep.contains(where: { $0 != nil }) ? keep : nil
        }
        if let topics {
            let keep = topics.filter { $0.offset != offset }
            self.topics = keep.isEmpty ? nil : keep
        }
        for index in decisions.indices where decisions[index].offset == offset { decisions[index].offset = nil }
        for index in tasks.indices where tasks[index].offset == offset { tasks[index].offset = nil }
    }
}

enum MeetingWork: Equatable, Codable, Sendable {
    case transcribe(UUID?)
    case wordsOnly(UUID?)
    case notes

    var requestedTrack: UUID? {
        switch self {
        case .notes: nil
        case .transcribe(let id), .wordsOnly(let id): id
        }
    }
}

/// A checkpoint, never a credential. Its random setup identifier must match
/// this iPhone’s current, independently approved Keychain configuration.
struct RemoteJob: Codable, Equatable, Sendable {
    /// The same track ID may later receive a longer, verified Watch file.
    /// Keep the exact approved source until the transcript is committed.
    struct SourceSnapshot: Codable, Equatable, Sendable {
        let meeting: UUID
        let track: RecordingTrack
        let inode: UInt64
        let bytes: Int64
        let modified: Date
    }

    var setup: UUID
    var automatic: Bool? = nil
    var source: UUID?
    var duration: TimeInterval?
    var count: Int?
    var next = 0
    var nextStart: TimeInterval? = nil
    var words: [Quote] = []
    var waitingForReply = false
    var sourceSnapshot: SourceSnapshot? = nil
}

struct Meeting: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var started: Date = Date()
    var tracks: [RecordingTrack] = []
    var transcript: [Quote] = []
    var notes: MeetingNotes = MeetingNotes()
    var language: String = "en-US"
    var status: String = ""
    var sourceTrackID: UUID? = nil
    var sourceReason: String? = nil
    var pendingWork: MeetingWork? = nil
    var sample: Bool = false
    var shortcutDraft: String? = nil
    var myNotes: String? = nil
    /// The library retains timing and device labels after audio is discarded.
    var interrupted: Bool? = nil
    var backupSourceID: UUID? = nil
    /// Deduplication key for an independent recording whose local ID also
    /// names a restored text copy. It has no effect on audio or consent.
    var textExportID: UUID? = nil
    var recordedDuration: TimeInterval? = nil
    var recordedOn: [Mic]? = nil
    var remoteJob: RemoteJob? = nil
    var transcriptProvider: String? = nil
    var notesProvider: String? = nil
    /// Set by the phone only after a positive Watch capture report.
    var watchTransferDeadline: Date? = nil
    /// Device label only. File IDs and source details retire with the audio.
    var transcribedOn: Mic? = nil
    /// iPhone only. A missing value applies the normal 30-day policy.
    var keepAudio: Bool? = nil
    /// The handoff may prefer Watch before the file is decoded. An explicit
    /// source choice or a paid checkpoint must never inherit this preference.
    var handoffPreference: Bool? = nil
    /// A saved duration is also the durable tombstone in older libraries.
    /// A transcript by itself can never bring a text-only record back to life.
    var audioRetired: Bool {
        recordedDuration != nil || backupSourceID != nil || (tracks.isEmpty && !transcript.isEmpty)
    }
    var duration: TimeInterval { recordedDuration ?? tracks.map(\.duration).max() ?? 0 }
    var hasSilentPhoneTrack: Bool { tracks.contains { $0.mic == .phone && $0.noSignal == true } }
    var hasSilentWatchTrack: Bool { tracks.contains { $0.mic == .watch && $0.noSignal == true } }
    var hasSilentAudio: Bool { tracks.contains { $0.noSignal == true } }
    var hasOnlySilentAudio: Bool { !tracks.isEmpty && tracks.allSatisfy { $0.noSignal == true } }
    var silentAudioStatus: String {
        if hasSilentWatchTrack && hasSilentPhoneTrack {
            return "No sound in the Watch or iPhone recording. Check both microphones and try a short recording."
        }
        let source = hasSilentWatchTrack ? "Watch" : "iPhone"
        return "No sound in the \(source) recording. Check the microphone and try a short recording."
    }
    var hasTranscriptEdits: Bool {
        transcript.contains { $0.originalText != nil || $0.speaker != nil }
    }
}

enum ScheduledMics: String, Codable, Sendable, CaseIterable {
    case watch = "Watch"
    case phone = "iPhone"
    case both = "Both"

    func includes(_ device: Mic) -> Bool {
        self == .both || (self == .watch && device == .watch) || (self == .phone && device == .phone)
    }
}

struct Preset: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var start: Date
    var end: Date
    var revision: Date = Date()
    var cancelled: Bool = false
    var acknowledged: Bool = false
    var microphones: ScheduledMics? = nil
    /// Explicit permission for the selected device(s) to reserve their
    /// microphone ahead of time. Missing in builds through 15.
    var prepareEarly: Bool? = nil
    /// A distinct, per-meeting choice to occupy the microphone for a longer
    /// wait. Never inferred from enabling the ordinary early preparation.
    var reserveOnSave: Bool? = nil
    /// Only an explicit Watch booking can delegate to this phone. Keep
    /// "Watch" on the wire so older companions never infer dual recording.
    var iPhoneBackup: Bool? = nil
    /// Opt-in for this iPhone appointment only. Existing and Watch bookings
    /// must never acquire microphone authority when automation is enabled.
    var calendarStart: Bool? = nil
    /// Per-booking trial. Older schedules retain their original preparation window.
    var fiveMinuteWatchStandby: Bool? = nil

    var usesFiveMinuteWatchStandby: Bool {
        fiveMinuteWatchStandby == true && microphones == .watch && prepareEarly == true &&
            iPhoneBackup != true && calendarStart != true && reserveOnSave != true
    }

    var usesCalendarStart: Bool {
        calendarStart == true && microphones == .phone && iPhoneBackup != true &&
            prepareEarly == true && reserveOnSave != true
    }

    /// Schedules from the first private build have no microphone setting.
    var target: ScheduledMics { microphones ?? .watch }

    var usesPhoneBackup: Bool {
        microphones == .watch && prepareEarly == true && reserveOnSave != true && iPhoneBackup == true
    }

    /// Capability only. iPhone must also have a current, explicit refusal.
    func includesRecorder(_ device: Mic) -> Bool {
        target.includes(device) || (device == .phone && usesPhoneBackup)
    }
}
