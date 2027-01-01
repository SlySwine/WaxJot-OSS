#if !os(watchOS)
import Foundation

/// A search result references the exact row even when two speakers overlap.
/// Only the corrected, currently visible transcript can appear in results.
struct TranscriptMatch: Identifiable, Equatable, Sendable {
    let id: UUID
    let offset: TimeInterval
    let speaker: String?
    let before: String
    let match: String
    let after: String

    private init(_ quote: Quote, range: Range<String.Index>?) {
        id = quote.id
        offset = quote.offset
        speaker = quote.speaker
        let source = quote.text
        if let range {
            let start = source.index(range.lowerBound, offsetBy: -55, limitedBy: source.startIndex) ?? source.startIndex
            let end = source.index(range.upperBound, offsetBy: 90, limitedBy: source.endIndex) ?? source.endIndex
            before = (start > source.startIndex ? "…" : "") + source[start..<range.lowerBound]
            match = String(source[range])
            after = source[range.upperBound..<end] + (end < source.endIndex ? "…" : "")
        } else {
            before = String(source.prefix(145))
            match = ""
            after = source.dropFirst(145).isEmpty ? "" : "…"
        }
    }

    @concurrent static func find(_ input: String, in transcript: [Quote]) async throws -> [Self] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var found: [Self] = []
        for quote in transcript {
            try Task.checkCancellation()
            let range = quote.text.localizedStandardRange(of: query)
            if range != nil || quote.speaker?.localizedStandardContains(query) == true {
                found.append(Self(quote, range: range))
            }
        }
        return found
    }
}
#endif
