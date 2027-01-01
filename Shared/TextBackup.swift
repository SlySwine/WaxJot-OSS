#if !os(watchOS)
import Foundation

/// A separate document schema. No audio source, file path, device command,
/// schedule, queued job, or peer identifier is accepted from a backup.
struct TextBackup: Sendable {
    static let limit = 64 * 1024 * 1024
    enum Failure: LocalizedError {
        case noText, invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .noText: "There are no written meetings to back up yet."
            case .invalid: "Choose a valid WaxJot text backup. Your library is unchanged."
            case .tooLarge: "This text backup exceeds 64 MB. Your library is unchanged."
            }
        }
    }

    private struct Document: Codable {
        let format: String
        let version: Int
        let entries: [Entry]
    }

    private struct Entry: Codable, Sendable {
        let key: UUID
        let title: String
        let started: Date
        let duration: TimeInterval
        let interrupted: Bool?
        let transcript: [Quote]
        let language: String
        let notes: MeetingNotes
        let personal: String?
        let draft: String?

        init(_ meeting: Meeting) {
            key = meeting.textBackupKey
            title = meeting.title
            started = meeting.started
            duration = meeting.duration
            interrupted = meeting.interrupted
            transcript = meeting.transcript
            language = meeting.language
            notes = meeting.notes
            personal = meeting.myNotes
            draft = meeting.shortcutDraft
        }

        var restored: Meeting {
            Meeting(title: title, started: started, transcript: transcript, notes: notes, language: language,
                    shortcutDraft: draft, myNotes: personal, interrupted: interrupted, backupSourceID: key, recordedDuration: duration,
                    recordedOn: [])
        }

        var valid: Bool {
            let tasks = notes.tasks + notes.decisions + (notes.topics ?? [])
            func validTime(_ time: TimeInterval) -> Bool { (0..<Double(Int32.max)).contains(time) }
            guard !title.isEmpty, abs(started.timeIntervalSinceReferenceDate) < 1e11,
                  validTime(duration), Set(transcript.map(\.id)).count == transcript.count,
                  Set(tasks.map(\.id)).count == tasks.count,
                  tasks.allSatisfy({ validTime($0.offset ?? 0) }),
                  transcript.allSatisfy({ validTime($0.offset) }),
                  TextBackup.eligible(restored) else { return false }
            if notes.summarySources != nil || notes.questionSources != nil || notes.topics != nil {
                let unique = MeetingEvidence.uniqueOffsets(in: transcript)
                if let topics = notes.topics {
                    guard (1...6).contains(topics.count), topics.allSatisfy({ topic in
                        (1...80).contains(topic.text.count) && topic.offset.map(unique.contains) == true
                    }) else { return false }
                }
                if let times = notes.summarySources {
                    guard !notes.summary.isEmpty, (1...5).contains(times.count),
                          Set(times).count == times.count, times.allSatisfy(unique.contains) else { return false }
                }
                if let times = notes.questionSources {
                    guard times.count == notes.questions.count, times.compactMap({ $0 }).allSatisfy(unique.contains) else {
                        return false
                    }
                }
            }
            return true
        }
    }

    private let entries: [Entry]
    var count: Int { entries.count }

    /// A meeting belongs to the local date when it started. The next midnight
    /// can be 23 or 25 hours away, so include the last day by calendar.
    struct Days: Sendable, Equatable {
        private let start: Date
        private let end: Date

        init(from first: Date, through last: Date, calendar: Calendar = .current) {
            start = calendar.startOfDay(for: first)
            end = calendar.dateInterval(of: .day, for: last)?.end ?? start
        }

        func includes(_ meeting: Meeting) -> Bool {
            meeting.started.timeIntervalSince(start) >= 0 && meeting.started < end
        }
    }

    static func count(in meetings: [Meeting], days: Days?) -> Int {
        meetings.count { eligible($0) && days?.includes($0) != false }
    }

    static func eligible(_ meeting: Meeting) -> Bool {
        !meeting.sample && (!meeting.transcript.isEmpty || meeting.notes != MeetingNotes() ||
            !(meeting.shortcutDraft ?? "").isEmpty || !(meeting.myNotes ?? "").isEmpty)
    }

    static func encode(_ meetings: [Meeting], days: Days? = nil) throws -> Data {
        let entries = meetings.compactMap { meeting in
            eligible(meeting) && days?.includes(meeting) != false ? Entry(meeting) : nil
        }
        guard !entries.isEmpty else { throw Failure.noText }
        try validate(entries)
        let document = Document(format: "WaxJot Text", version: 1, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(document)
        guard bytes.count <= limit else { throw Failure.tooLarge }
        return bytes
    }

    static func read(_ bytes: Data) throws -> Self {
        guard bytes.count <= limit else { throw Failure.tooLarge }
        guard let document = try? JSONDecoder().decode(Document.self, from: bytes),
              document.format == "WaxJot Text", document.version == 1 else { throw Failure.invalid }
        try validate(document.entries)
        return Self(entries: document.entries)
    }

    private static func validate(_ entries: [Entry]) throws {
        guard !entries.isEmpty, Set(entries.map(\.key)).count == entries.count else { throw Failure.invalid }
        for entry in entries {
            try Task.checkCancellation()
            guard entry.valid else { throw Failure.invalid }
        }
    }

    private func newItems(in index: LibraryIndex) -> [Entry] {
        // An audio-only handoff is not a copy of the text. Keep its tracks
        // and processing permissions completely separate from restored text.
        let existing = Set(index.meetings.compactMap { row in
            row.backupSourceID != nil || Self.eligible(row) ? row.textBackupKey : nil
        })
        return entries.filter { !existing.contains($0.key) }
    }

    func newCount(in index: LibraryIndex) -> Int { newItems(in: index).count }

    /// Always restore into fresh local IDs, even after an explicit deletion.
    /// Retain the backup key only for safe deduplication on subsequent imports.
    @discardableResult func merge(into index: inout LibraryIndex) -> Int {
        let items = newItems(in: index)
        index.meetings.append(contentsOf: items.map(\.restored))
        index.separateRestoredText()
        index.meetings.sort { $0.started > $1.started }
        return items.count
    }
}

private extension Meeting {
    var textBackupKey: UUID { backupSourceID ?? textExportID ?? id }
}

extension LibraryIndex {
    /// An earlier text restore can share the ID of a later Watch delivery.
    /// Keep the original text key stable. Assign the recording a separate
    /// export identity once, even if either row is later edited or deleted.
    mutating func separateRestoredText() {
        let restored = Set(meetings.compactMap(\.backupSourceID))
        guard !restored.isEmpty else { return }
        for i in meetings.indices where meetings[i].backupSourceID == nil &&
            meetings[i].textExportID == nil && restored.contains(meetings[i].id) {
            meetings[i].textExportID = UUID()
        }
    }
}
#endif
