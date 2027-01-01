#if !os(watchOS)
import Foundation

/// At most one visible excerpt per meeting. Keep the actual quote ID, since
/// speakers can overlap and a time alone cannot identify the right passage.
struct LibraryMatch: Sendable, Equatable {
    enum Source: String, Sendable {
        case title = "Title", summary = "Summary", question = "Question", topic = "Topic"
        case personal = "My notes", draft = "Draft", task = "Action", decision = "Decision"
        case transcript = "Transcript", speaker = "Speaker"
    }

    let source: Source
    let quoteID: UUID?
    let before: String
    let match: String
    let after: String

    @concurrent static func find(_ input: String, in meetings: [Meeting]) async throws -> [UUID: Self] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [:] }
        var results: [UUID: Self] = [:]
        for meeting in meetings {
            try Task.checkCancellation()
            results[meeting.id] = try firstMatch(in: meeting, for: query)
        }
        return results
    }

    private static func firstMatch(in meeting: Meeting, for query: String) throws -> Self? {
        func hit(_ kind: Source, _ text: String?, quote: UUID? = nil) -> Self? {
            guard let text, let range = text.localizedStandardRange(of: query) else { return nil }
            let start = text.index(range.lowerBound, offsetBy: -24, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(range.upperBound, offsetBy: 64, limitedBy: text.endIndex) ?? text.endIndex
            return Self(source: kind, quoteID: quote,
                        before: (start > text.startIndex ? "…" : "") + text[start..<range.lowerBound],
                        match: String(text[range]),
                        after: text[range.upperBound..<end] + (end < text.endIndex ? "…" : ""))
        }
        let notes = meeting.notes
        if let top = hit(.title, meeting.title) ?? hit(.summary, notes.summary) { return top }
        for question in notes.questions {
            if let result = hit(.question, question) { return result }
        }
        for topic in notes.topics ?? [] {
            if let result = hit(.topic, topic.text) { return result }
        }
        if let result = hit(.personal, meeting.myNotes) ?? hit(.draft, meeting.shortcutDraft) { return result }
        for (kind, rows) in [(Source.task, notes.tasks), (.decision, notes.decisions)] {
            for row in rows {
                if let result = hit(kind, row.text) ?? hit(kind, row.owner) ?? hit(kind, row.due) {
                    return result
                }
            }
        }
        for quote in meeting.transcript {
            try Task.checkCancellation()
            if let result = hit(.transcript, quote.text, quote: quote.id) ??
                hit(.speaker, quote.speaker, quote: quote.id) { return result }
        }
        return nil
    }
}
#endif
