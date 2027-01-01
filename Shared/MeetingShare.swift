#if !os(watchOS)
import Foundation

/// Explicit allow-list. Excludes private notes, draft responses, original
/// uncorrected words, device details, account information and all audio.
enum MeetingShare: String, CaseIterable, Identifiable {
    case notes = "Notes"
    case transcript = "Transcript"
    case both = "Both"
    var id: String { rawValue }

    static func choices(for meeting: Meeting) -> [Self] {
        let notes = meeting.notes
        let hasNotes = !notes.summary.isEmpty || !notes.decisions.isEmpty || !notes.questions.isEmpty ||
            !notes.tasks.isEmpty || notes.topics?.isEmpty == false
        if !hasNotes { return meeting.transcript.isEmpty ? [] : [.transcript] }
        return meeting.transcript.isEmpty ? [.notes] : [.notes, .transcript, .both]
    }

    func text(for meeting: Meeting) -> String {
        guard Self.choices(for: meeting).contains(self) else { return "" }
        var lines = [meeting.title, meeting.sample ? "WaxJot sample meeting" :
                     meeting.started.formatted(date: .abbreviated, time: .shortened)]
        func stamp(_ time: TimeInterval) -> String {
            guard time.isFinite, time >= 0, time < Double(Int32.max) else { return "" }
            let t = Int(time)
            if t >= 3600 { return String(format: "[%d:%02d:%02d]", t / 3600, t / 60 % 60, t % 60) }
            return String(format: "[%02d:%02d]", t / 60, t % 60)
        }
        let unique = self == .both ? MeetingEvidence.uniqueOffsets(in: meeting.transcript) : []
        func cited(_ text: String, _ time: TimeInterval?) -> String {
            guard self == .both, let time, unique.contains(time), !stamp(time).isEmpty else { return text }
            return text + " " + stamp(time)
        }

        let notes = meeting.notes
        if self != .transcript {
            if !notes.summary.isEmpty {
                lines += ["", "Summary", notes.summary]
                if self == .both, let sources = notes.summarySources {
                    let stamps = sources.filter(unique.contains).map(stamp).filter { !$0.isEmpty }
                    if !stamps.isEmpty { lines.append(stamps.joined(separator: " ")) }
                }
            }
            if let topics = notes.topics, !topics.isEmpty {
                lines += ["", "Topics"] + topics.map { cited($0.text, $0.offset) }
            }
            if !notes.decisions.isEmpty {
                lines += ["", "Decisions"] + notes.decisions.map { cited($0.text, $0.offset) }
            }
            if !notes.tasks.isEmpty {
                lines += ["", "Action items"]
                for task in notes.tasks {
                    let label = [task.text, task.owner, task.due].compactMap { $0 }.joined(separator: " · ")
                    lines.append(cited((task.done ? "[x] " : "[ ] ") + label, task.offset))
                }
            }
            if !notes.questions.isEmpty {
                lines += ["", "Open questions"]
                for (index, text) in notes.questions.enumerated() {
                    lines.append(cited(text, notes.sourceForQuestion(at: index)))
                }
            }
        }
        if self != .notes {
            lines += ["", "Transcript"]
            for quote in meeting.transcript {
                let speaker = quote.speaker.map { $0 + "  " } ?? ""
                lines.append(stamp(quote.offset) + "  " + speaker + quote.text)
            }
        }
        return lines.joined(separator: "\n")
    }
}
#endif
