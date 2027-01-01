import Foundation
import Testing
@testable import WaxJotCore

@Suite("Monthly Astra audio counters")
struct AstraUsageTests {
    @Test func unknownRepliesNeverReplenishAutomaticTime() throws {
        var value = AstraUsage.current(nil)
        value.attempted(120)
        value.observed(input: 4_000, output: 70)
        value.attempted(240)
        let restored = try JSONDecoder().decode(AstraUsage.self, from: JSONEncoder().encode(value))
        #expect(restored.attempts == 2 && restored.reported == 1)
        #expect(restored.seconds == 360 && restored.input == 4_000 && restored.output == 70)
        #expect(restored.allowsRemaining(3_240, automatic: true, limit: 1))
        #expect(!restored.allowsRemaining(3_241, automatic: true, limit: 1))
        #expect(restored.allowsRemaining(3_241, automatic: false, limit: 1))
        #expect(restored.allowsRemaining(3_241, automatic: true, limit: nil))
    }

    @Test func calendarRollsForwardInUTCWithoutResetOnClockRollback() throws {
        let first = Date(timeIntervalSince1970: 0)
        let janEnd = first.addingTimeInterval(31 * 86400 - 1)
        var jan = AstraUsage.current(nil, at: first)
        jan.attempted(220)
        #expect(AstraUsage.current(jan, at: janEnd) == jan)
        var feb = AstraUsage.current(jan, at: janEnd.addingTimeInterval(1))
        #expect(feb.month == 197002 && feb.seconds == 0 && feb.attempts == 0)
        feb.attempted(40)
        #expect(AstraUsage.current(feb, at: janEnd) == feb)
    }

    @Test func handoffAndTextBackupDoNotContainMeterData() throws {
        var library = LibraryIndex()
        library.astraUsage = AstraUsage.current(nil)
        library.astraUsage?.attempted(300)
        library.astraUsage?.observed(input: 4219, output: 240)
        library.astraUsage?.observed(input: 888, output: 888)
        #expect(library.astraUsage?.reported == 1)
        let id = UUID()
        let row = Meeting(id: id, title: "Synthetic", started: Date(), transcript: [Quote(offset: 0, text: "hello")])
        library.meetings = [row]
        let backup = String(decoding: try TextBackup.encode(library.meetings), as: UTF8.self)
        #expect(!backup.contains("astraUsage"))
        library.deleteMeeting(id)
        #expect(library.astraUsage?.seconds == 300)
        #expect(library.astraUsage?.input == 4219)
        let stored = try JSONEncoder().encode(library)
        #expect(try JSONDecoder().decode(LibraryIndex.self, from: stored) == library)
    }

    @Test func invalidThresholdsAndDurationsDoNotExpandApproval() throws {
        let valid = ProcessingSetup(voice: .astra, notes: .plan,
            origin: URL(string: "https://test.example.chatgpt.site"),
            automaticSince: Date(), siteID: UUID(), automaticAstraHours: 40)
        #expect(valid.valid && valid.automaticAstraHours == 40)
        let meter = AstraUsage.current(nil)
        #expect(!meter.allowsRemaining(.infinity, automatic: true, limit: 12))
        #expect(!meter.allowsRemaining(1, automatic: true, limit: -1))
        #expect(!meter.allowsRemaining(1, automatic: true, limit: Int.max))
    }
}
