import Foundation
import Testing
@testable import WaxJotCore

@Suite("Per-recording OpenAI approval and recovery")
struct ProcessingConsentTests {
    let now = Date(timeIntervalSinceReferenceDate: 1200)
    let setup = UUID()

    func pending(_ time: Date) -> Meeting {
        Meeting(title: "English and Spanish", started: time, tracks: [
            RecordingTrack(id: UUID(), mic: .watch, started: time, duration: 81, fileName: "track.aac")
        ], pendingWork: .transcribe(nil))
    }

    @Test func noEarlierAudioOrImportedTextIsAutomaticallySent() {
        let before = pending(now.addingTimeInterval(-1))
        let after = pending(now.addingTimeInterval(1))
        #expect(!before.canStartCloudJob(setup: setup, since: now))
        #expect(!after.canStartCloudJob(setup: setup, since: nil))
        #expect(after.canStartCloudJob(setup: setup, since: now))
        var late = after
        late.tracks += before.tracks
        #expect(!late.canStartCloudJob(setup: setup, since: now))
        var text = after
        text.transcript = [Quote(offset: 0, text: "Do not send this automatically.")]
        text.pendingWork = .notes
        #expect(!text.canStartCloudJob(setup: setup, since: now))
        text.remoteJob = RemoteJob(setup: setup)
        #expect(text.canStartCloudJob(setup: setup, since: nil))
        #expect(!text.canStartCloudJob(setup: UUID(), since: now))
        text.sample = true
        #expect(!text.canStartCloudJob(setup: setup, since: now))
    }

    @Test func retriesCannotChangeDestinationInTheBackground() throws {
        var meeting = pending(now.addingTimeInterval(1))
        meeting.remoteJob = RemoteJob(setup: setup)
        #expect(!meeting.canStartCloudJob(setup: UUID(), since: now))
        meeting.remoteJob?.waitingForReply = true
        #expect(!meeting.canStartCloudJob(setup: setup, since: now))
        let data = try JSONEncoder().encode(meeting)
        var relaunched = try JSONDecoder().decode(Meeting.self, from: data)
        #expect(!relaunched.canStartCloudJob(setup: setup, since: now))
        relaunched.remoteJob?.waitingForReply = false
        #expect(relaunched.canStartCloudJob(setup: setup, since: nil))
    }

    @Test func partialTranscriptDoesNotRetireOriginalsOrEscapeIntoBackups() throws {
        var meeting = pending(now)
        let id = meeting.tracks[0].id
        meeting.myNotes = "My notes."
        var job = RemoteJob(setup: setup)
        job.source = id
        job.next = 2
        job.words = [Quote(offset: 1, text: "Private partial words")]
        meeting.remoteJob = job
        #expect(!meeting.audioRetired)
        let backup = String(decoding: try TextBackup.encode([meeting]), as: UTF8.self)
        #expect(!backup.contains("Private partial words"))
        #expect(!backup.contains(setup.uuidString))
        #expect(!backup.contains(id.uuidString))
        var index = LibraryIndex()
        index.meetings = [meeting]
        index.meetings[0].recordedDuration = meeting.duration
        index.retireAudio(for: meeting.id)
        #expect(index.meetings[0].remoteJob == nil)
        #expect(index.meetings[0].tracks.isEmpty)
        #expect(index.awaitingDeletion == [id])
    }

    @Test func afterFinalCommitKeepOnlyApprovalForGeneratingNotes() {
        var meeting = pending(now)
        let id = meeting.tracks[0].id
        var job = RemoteJob(setup: setup)
        job.source = id
        job.next = 2
        job.words = [Quote(offset: 1, text: "The transcript.")]
        meeting.remoteJob = job
        meeting.transcript = job.words
        meeting.pendingWork = .notes
        var index = LibraryIndex()
        index.meetings = [meeting]
        index.retireAudio(for: meeting.id)
        let saved = index.meetings[0]
        #expect(saved.remoteJob == RemoteJob(setup: setup))
        #expect(saved.audioRetired)
        #expect(saved.tracks.isEmpty)
        #expect(saved.transcript.count == 1)
        #expect(index.awaitingDeletion == [id])
    }

    @Test func migrationWhileWritingNotesNeverReopensABillableRequest() {
        var meeting = pending(now)
        meeting.transcript = [Quote(offset: 1, text: "The transcript.")]
        meeting.pendingWork = .notes
        meeting.tracks = []
        meeting.remoteJob = RemoteJob(setup: setup)
        meeting.remoteJob?.waitingForReply = true
        var index = LibraryIndex()
        index.meetings = [meeting]
        index.applyRetention(on: .phone)
        #expect(index.meetings[0].remoteJob?.waitingForReply == true)
        #expect(!index.meetings[0].canStartCloudJob(setup: setup, since: now))
    }
}
