import Foundation
import Testing
@testable import WaxJotCore

@Suite("Transcript acceptance before generating notes")
struct TranscriptValidityTests {
    @Test func punctuationAndRepeatedGapsAreNotSpeech() {
        #expect(!TranscriptValidity.hasSpeech([]))
        for line in ["", "  \n", "…", "[inaudible]", " [ INAUDIBLE ]! ", "[inaudible]…\n[Inaudible]."] {
            #expect(!TranscriptValidity.hasSpeech([Quote(offset: 1, text: line, speaker: "Voice 1 · Part 2")]))
        }
    }

    @Test func actualWordsOrNumbersSurviveGaps() {
        for line in ["inaudible", "[inaudible] Sí.", "Četvrtak [inaudible]", "7", "是", "I"] {
            #expect(TranscriptValidity.hasSpeech([Quote(offset: 0, text: line)]))
        }
    }

    @Test func silentAndInaudiblePartsSurviveRelaunchForConfirmedRetry() throws {
        let track = RecordingTrack(id: UUID(), mic: .phone, started: Date(), duration: 30, fileName: "fixture.aac")
        var job = RemoteJob(setup: UUID(), source: track.id, duration: 30, count: 2)
        job.words = try AstraOutput.transcript(
            #"{"part":1,"complete":true,"silent":true,"lines":[]}"#, part: 1, start: 0, duration: 15)
        job.next = 1
        job.nextStart = 15
        #expect(throws: AstraOutput.Failure.changed) { try job.completedTranscript() }
        job.words += try AstraOutput.transcript(
            #"{"part":2,"complete":true,"silent":false,"lines":[{"start":0.25,"voice":1,"text":"[inaudible]"}]}"#,
            part: 2, start: 15, duration: 15)
        job.next = 2
        job.nextStart = 30
        let meeting = Meeting(title: "Fixture", tracks: [track], remoteJob: job)
        let saved = try JSONEncoder().encode(LibraryIndex(meetings: [meeting]))
        var library = try JSONDecoder().decode(LibraryIndex.self, from: saved)
        library.applyRetention(on: .phone)
        let restored = try #require(library.meetings.first?.remoteJob)
        #expect(throws: AstraOutput.Failure.noSpeech) { try restored.completedTranscript() }
        #expect(!TranscriptValidity.hasSpeech(restored.words))
        #expect(restored == job)
        #expect(library.meetings.first?.tracks == [track])
        #expect(library.pendingAudioRemoval(for: meeting.id).isEmpty)
    }

    @Test func mixedRecordingKeepsEveryOriginalGapAndTime() throws {
        let words = [
            Quote(offset: 0, text: "[inaudible]"),
            Quote(offset: 42.625, text: "U petak.", speaker: "Voice 1 · Part 3"),
            Quote(offset: 44.875, text: "[inaudible]")
        ]
        var job = RemoteJob(setup: UUID(), count: 3, next: 3, words: words, waitingForReply: true)
        #expect(throws: AstraOutput.Failure.changed) { try job.completedTranscript() }
        job.waitingForReply = false
        #expect(try job.completedTranscript() == words)
    }
}
