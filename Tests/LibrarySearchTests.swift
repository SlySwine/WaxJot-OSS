import Foundation
import Testing
@testable import WaxJotCore

@Suite("Library search")
struct LibrarySearchTests {
    @Test func showTheExactMatchInTheCurrentTranscript() async throws {
        let first = Quote(offset: 5, text: "Suggested date", speaker: "Ana")
        let second = Quote(offset: 5, text: "Ispravka. Ne u četvrtak.", speaker: "Maja",
                           originalText: "Discarded draft")
        let meeting = Meeting(title: "Studio visit", transcript: [first, second])
        let rows = try await LibraryMatch.find("  CETVRTAK  ", in: [meeting])
        let row = try #require(rows[meeting.id])
        #expect(row.quoteID == second.id)
        #expect(row.match == "četvrtak")
        #expect(row.before + row.match + row.after == second.text)
        #expect(try await LibraryMatch.find("discarded", in: [meeting]).isEmpty)
        #expect(try await LibraryMatch.find("Maja", in: [meeting])[meeting.id]?.quoteID == second.id)
    }

    @Test func allNoteFieldsStaySearchableInEveryMatchingMeeting() async throws {
        let notes = MeetingNotes(
            summary: "Tomorrow’s shipment", decisions: [NoteItem(text: "Hold payment", owner: "Ana")],
            tasks: [NoteItem(text: "Send the report", owner: "Enrique", due: "Friday")],
            questions: ["When will it arrive?"], topics: [NoteItem(text: "Delivery route")]
        )
        let one = Meeting(title: "Reunión", notes: notes, shortcutDraft: "Address confirmed",
                          myNotes: "Call the courier")
        let two = Meeting(title: "Enrique’s check-in")
        let fields: [(String, LibraryMatch.Source)] = [
            ("reunion", .title), ("SHIPMENT", .summary), ("hold payment", .decision), ("Ana", .decision),
            ("the report", .task), ("FRIDAY", .task), ("Enrique", .task), ("arrive", .question),
            ("route", .topic), ("courier", .personal), ("confirmed", .draft)
        ]
        for (search, expected) in fields {
            let matches = try await LibraryMatch.find(search, in: [one, two])
            let row = try #require(matches[one.id])
            #expect(row.source == expected)
            #expect(row.quoteID == nil)
            #expect(matches.count == (search == "Enrique" ? 2 : 1))
        }
        #expect(try await LibraryMatch.find(" \n ", in: [one, two]).isEmpty)
    }

    @Test func longTranscriptsReturnOnlyTheSpokenContextWithoutSplittingCharacters() async throws {
        let family = "👩🏽‍🚀"
        let paragraph = String(repeating: family, count: 1000)
        let passage = Quote(offset: 8, text: paragraph + "mañana" + paragraph)
        let meeting = Meeting(title: "Handover", transcript: [passage])
        let result = try await LibraryMatch.find("MANANA", in: [meeting])
        let match = try #require(result[meeting.id])
        #expect(match.match == "mañana")
        #expect(match.before == "…" + String(repeating: family, count: 24))
        #expect(match.after == String(repeating: family, count: 64) + "…")
    }

    @Test func cancellationStopsAnObsoleteQuery() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LibraryMatch.find("margin", in: [Meeting(title: "Margins")])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
