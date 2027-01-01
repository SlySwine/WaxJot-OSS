import Foundation
import Testing
@testable import WaxJotCore

@Suite("Citations survive text-only meetings")
struct MeetingSourceTests {
    let first = Quote(offset: 19.4, text: "No está aprobado el pedido.")
    let second = Quote(offset: 283.3, text: "Ko može odobriti narudžbu?")
    let answer = """
    {"items":[
        {"kind":"summary","line":1,"text":"The order is not approved.","quote":"No está aprobado"},
        {"kind":"decision","line":1,"text":"The order is not approved.","quote":"No está aprobado"},
        {"kind":"question","line":2,"text":"Who can approve the order?","quote":"Ko može odobriti narudžbu?"}
    ]}
    """

    @Test func originalAnchorsSurviveDeletionAndBackup() throws {
        let quotes = [first, second]
        let notes = try AstraOutput.notes(answer, transcript: quotes)
        #expect(notes.summarySources == [first.offset])
        #expect(notes.sourceForQuestion(at: 0) == second.offset)
        #expect(notes.sourceForQuestion(at: 1) == nil)
        let meeting = Meeting(title: "Private fixture", started: Date(), transcript: quotes, notes: notes)
        let archive = try TextBackup.read(TextBackup.encode([meeting]))
        var restored = LibraryIndex()
        #expect(archive.merge(into: &restored) == 1)
        let newRow = try #require(restored.meetings.first)
        #expect(newRow.notes == notes && newRow.tracks.isEmpty)
        #expect(newRow.transcript == meeting.transcript)
    }

    @Test func doNotInventOrMisalignAnchors() throws {
        var overlapping = second
        overlapping.offset = first.offset
        let notes = try AstraOutput.notes(answer, transcript: [first, overlapping])
        #expect(notes.summarySources == nil)
        #expect(notes.sourceForQuestion(at: 0) == nil)
        #expect(!notes.summary.isEmpty && !notes.questions.isEmpty)
    }

    @Test func transcriptEditsReleaseOnlyAffectedAnchors() throws {
        var notes = try AstraOutput.notes(answer, transcript: [first, second])
        notes.clearCitation(at: first.offset)
        #expect(notes.summarySources == nil && notes.decisions.first?.offset == nil)
        #expect(notes.sourceForQuestion(at: 0) == second.offset)
        notes.clearCitation(at: second.offset)
        #expect(notes.questionSources == nil)
        #expect(notes.questions.count == 1 && !notes.summary.isEmpty)
    }

    @Test func laterTranslatedDeadlineSurvivesTaskDeduplication() throws {
        let initial = Quote(offset: 10, text: "I’ll send the $1,500 quote Thursday.", speaker: "Maja")
        let changed = Quote(offset: 120, text: "Ispravka. Ponudu ću poslati u petak, ne u četvrtak.", speaker: "Maja")
        let response = """
        {"items":[
          {"kind":"task","line":1,"text":"Send the quote.","quote":"send the $1,500 quote","due":"Thursday"},
          {"kind":"task","line":2,"text":"Send the quote.","quote":"Ponudu ću poslati u petak","due":"Friday"}
        ]}
        """
        let notes = try AstraOutput.notes(response, transcript: [initial, changed])
        #expect(notes.tasks.count == 1)
        #expect(notes.tasks.first?.offset == changed.offset)
        #expect(notes.tasks.first?.due == "Friday")
    }

    @Test func forgedOrStaleBackupAnchorsAreRejected() throws {
        var meeting = Meeting(title: "Test", started: Date(), transcript: [first, second])
        meeting.notes = try AstraOutput.notes(answer, transcript: meeting.transcript)
        meeting.notes.summarySources = [1_200]
        #expect(throws: TextBackup.Failure.self) { try TextBackup.encode([meeting]) }
        meeting.notes.summarySources = nil
        meeting.notes.questionSources = [first.offset, second.offset]
        #expect(throws: TextBackup.Failure.self) { try TextBackup.encode([meeting]) }
        let old = Data(#"{"summary":"Legacy","decisions":[],"tasks":[],"questions":["What happened?"]}"#.utf8)
        let prior = try JSONDecoder().decode(MeetingNotes.self, from: old)
        #expect(prior.summarySources == nil && prior.questionSources == nil)
    }
}
