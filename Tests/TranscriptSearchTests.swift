import Foundation
import Testing
@testable import WaxJotCore

@Suite("Search original meeting language on iPhone")
struct TranscriptSearchTests {
    @Test func matchWithoutAccentsAndOpenTheExactVoiceEvenWithEqualTimes() async throws {
        let a = Quote(offset: 10, text: "La reunión terminó.", speaker: "Ana")
        let b = Quote(offset: 10, text: "Četvrtak više ne odgovara.", speaker: "Adnan")
        let c = Quote(offset: 20, text: "Friday is fine.", speaker: "Ana", originalText: "Discarded wording.")
        let rows = [a, b, c]
        let bosnian = try await TranscriptMatch.find("  cetvrtak ", in: rows)
        #expect(bosnian.first?.id == b.id)
        #expect(bosnian.first?.match == "Četvrtak")
        #expect(try await TranscriptMatch.find("REUNION", in: rows).first?.id == a.id)
        #expect(try await TranscriptMatch.find("Ana", in: rows).map(\.id) == [a.id, c.id])
        #expect(try await TranscriptMatch.find("discarded", in: rows).isEmpty)
        #expect(try await TranscriptMatch.find(" \n", in: rows).isEmpty)
    }

    @Test func snippetsBringTheFirstHitIntoViewWithoutCopyingLongSections() async throws {
        let text = String(repeating: "📎 ", count: 500) + "BUDGET" + String(repeating: " and more", count: 600)
        let entry = Quote(offset: 5_700, text: text)
        let results = try await TranscriptMatch.find("budget", in: [entry])
        let hit = try #require(results.first)
        #expect(hit.before.first == "…" && hit.after.last == "…")
        #expect(hit.match == "BUDGET" && hit.before.count < 60 && hit.after.count < 95)
        #expect(hit.offset == 5_700)
    }
}
