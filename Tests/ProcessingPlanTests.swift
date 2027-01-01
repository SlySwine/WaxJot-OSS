import Foundation
import Testing
@testable import WaxJotCore

private func pairedMeeting() -> Meeting {
    let tracks = Mic.allCases.map {
        RecordingTrack(id: UUID(), mic: $0, started: Date(), duration: 900, fileName: "audio.aac")
    }
    return Meeting(title: "Two recorders", tracks: tracks)
}

@Test func plannedSourceSurvivesRestartAndLateArrivals() throws {
    var meeting = pairedMeeting()
    let preferred = meeting.tracks.removeLast()
    let first = meeting
    meeting.tracks.append(preferred)
    #expect(meeting.shouldRecompare(after: first))
    meeting.pendingWork = .transcribe(preferred.id)
    meeting.status = "New display wording"
    let copy = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
    #expect(copy.workToResume == .transcribe(preferred.id))
    #expect(!copy.shouldRecompare(after: first))
    #expect(copy.candidates == [preferred])
    meeting.tracks.removeLast()
    #expect(meeting.candidates.isEmpty)
}

@Test func finishedTranscriptRemainsWhenPeerArrives() {
    var meeting = pairedMeeting()
    let first = meeting
    meeting.transcript = [Quote(offset: 20, text: "Saved words")]
    meeting.sourceTrackID = meeting.tracks.first?.id
    meeting.tracks.removeLast()
    #expect(!meeting.shouldRecompare(after: first))
    #expect(meeting.workToResume == nil)
    meeting.status = "Writing notes…"
    #expect(meeting.workToResume == .notes)
    meeting.transcript[0].speaker = "Ana"
    meeting.status = "Transcribing…"
    #expect(meeting.workToResume == nil)
}

@Test func manualNotesAreRetainedEvenAfterSuspension() throws {
    var meeting = pairedMeeting()
    meeting.pendingWork = .transcribe(nil)
    let original = meeting
    meeting.notes.tasks.append(NoteItem(text: "Keep my action"))
    meeting.protectEdits(since: original)
    let copy = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
    #expect(copy.workToResume == .wordsOnly(nil))
    var withWords = copy
    withWords.transcript = [Quote(offset: 0, text: "Manual")]
    withWords.protectEdits(since: copy)
    #expect(withWords.workToResume == nil)
    #expect(withWords.notes.tasks.count == 1)
}
