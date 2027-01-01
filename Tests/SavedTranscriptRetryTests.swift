import Foundation
import Testing
@testable import WaxJotCore

@Suite("Saved transcripts after a failed notes request")
struct SavedTranscriptRetryTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func reopen(_ index: LibraryIndex) throws -> LibraryIndex {
        try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
    }

    @Test(arguments: [false, true])
    func editingDuringANotesRetrySurvivesLateWatchAudioAndRelaunch(editWords: Bool) throws {
        let account = UUID()
        let setup = ProcessingSetup(voice: .astra, notes: .plan,
            origin: URL(string: "https://test.example.chatgpt.site"), account: account,
            automaticSince: now, siteID: UUID())
        let phone = RecordingTrack(id: UUID(), mic: .phone, started: now, duration: 90, fileName: "phone.aac")
        let watch = RecordingTrack(id: UUID(), mic: .watch, started: now, duration: 90, fileName: "watch.aac")
        let writing = Meeting(title: "Review", started: now, tracks: [phone],
            transcript: [Quote(offset: 12, text: "The meeting is on Monday.")],
            notes: MeetingNotes(summary: "Review on Monday."), status: "Writing notes…",
            sourceTrackID: phone.id, pendingWork: .notes, remoteJob: RemoteJob(setup: setup.id))
        #expect(setup.mayProcessOffscreen(writing, activeAccount: account))
        var sent = writing
        sent.remoteJob?.waitingForReply = true
        var edited = sent
        if editWords {
            edited.transcript[0].originalText = sent.transcript[0].text
            edited.transcript[0].text = "The meeting is on Friday."
        } else {
            edited.notes.summary = "My replacement summary."
        }
        let expected = edited
        edited.protectEdits(since: sent)
        var index = LibraryIndex(meetings: [edited])
        index.insert(watch, in: Meeting(id: edited.id, title: "Peer", started: now))
        let saved = try #require(try reopen(index).meetings.first)
        #expect(saved.tracks == [phone, watch])
        #expect(saved.transcript == expected.transcript)
        #expect(saved.notes == expected.notes)
        #expect(saved.workToResume == nil)
        #expect(saved.remoteJob == nil)
        #expect(!setup.permits(saved))
    }

    @Test func notesAndAskAfterAudioExpiryUseOnlyTheCorrectedTranscript() throws {
        let stale = "Alice will send the report on Monday."
        let corrected = "Mira will bring the samples on Friday."
        let quote = Quote(offset: 18, text: corrected, speaker: "Mira", originalText: stale)
        let phone = RecordingTrack(id: UUID(), mic: .phone, started: now, duration: 90, fileName: "phone.aac")
        let failed = Meeting(title: "Review", started: now, tracks: [phone], transcript: [quote],
            status: "Transcript saved. The service returned an unexpected response.", sourceTrackID: phone.id)
        var index = LibraryIndex(meetings: [failed])
        index.applyRetention(on: .phone, at: failed.standardAudioExpiry)
        let saved = try #require(try reopen(index).meetings.first)
        #expect(saved.audioRetired && saved.tracks.isEmpty)
        #expect(saved.workToResume == nil)
        #expect(saved.transcript == [quote])
        for question in [nil, "When will Mira bring the samples?"] {
            let prompt = try AstraOutput.textPrompt(saved.transcript, question: question)
            #expect(prompt.contains(corrected))
            #expect(!prompt.contains(stale))
        }

        func reply(_ kind: String, _ words: String) -> String {
            #"{"items":[{"line":1,"kind":"\#(kind)","quote":"\#(words)","text":"\#(words)"}]}"#
        }
        #expect(throws: AstraOutput.Failure.invalidNotes) {
            try AstraOutput.notes(reply("summary", stale), transcript: saved.transcript)
        }
        #expect(try AstraOutput.answers(reply("answer", stale), transcript: saved.transcript).isEmpty)
        let notes = try AstraOutput.notes(reply("summary", corrected), transcript: saved.transcript)
        let answers = try AstraOutput.answers(reply("answer", corrected), transcript: saved.transcript)
        #expect(notes.summary == corrected && notes.summarySources == [quote.offset])
        #expect(answers.map(\.text) == [corrected])
        #expect(answers.first?.offset == quote.offset)
    }
}
