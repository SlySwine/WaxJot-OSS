import Foundation
import Testing
@testable import WaxJotCore

@Suite("Last Watch state was recording when iPhone stopped")
struct WatchStopFallbackTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func phoneMeeting(duration: TimeInterval = 120) -> Meeting {
        let start = now.addingTimeInterval(-duration)
        let phone = RecordingTrack(id: UUID(), mic: .phone, started: start,
                                   duration: duration, fileName: "generated.aac")
        var row = Meeting(title: "Fixture", started: start, tracks: [phone], pendingWork: .transcribe(nil))
        row.allowWatchTransfer(confirmed: true, duration: duration, now: now)
        return row
    }

    @Test(arguments: [120.0, 3_600, 12_000])
    func disconnectedWatchDoesNotStrandPhone(_ seconds: Double) throws {
        let row = phoneMeeting(duration: seconds)
        let id = row.id
        var index = LibraryIndex(meetings: [row])
        index.requestStop(id)
        let before = index
        let limit = min(300, max(60, seconds / 30))
        #expect(index.canQueueSavedWork(id, watchSession: id))
        #expect(row.watchWait(at: now.addingTimeInterval(limit - 1)) == 1)
        #expect(row.watchWait(at: now.addingTimeInterval(limit)) == nil)
        // Suspended offscreen work can be resumed after the wait is consumed.
        index.meetings[0].watchTransferDeadline = nil
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(restored.canQueueSavedWork(id, watchSession: id))
        #expect(restored.pendingStops == before.pendingStops)
        #expect(restored.pendingStops.contains(id))
        #expect(restored.meetings[0].candidates == row.tracks)
    }

    @Test func peerStopAndManualPhoneChoiceDoNotGrantCloudPermission() {
        let row = phoneMeeting()
        let id = row.id
        var index = LibraryIndex(meetings: [row], finished: [id])
        #expect(index.canQueueSavedWork(id, watchSession: id))
        #expect(row.watchWait(at: now) == 60)
        index.meetings[0].watchTransferDeadline = nil
        index.meetings[0].pendingWork = .transcribe(row.tracks[0].id)
        #expect(index.canQueueSavedWork(id, watchSession: id))
        #expect(index.meetings[0].watchWait(at: now) == nil)
        #expect(!index.meetings[0].canStartCloudJob(setup: UUID(), since: now))
        #expect(index.meetings[0].remoteJob == nil)
    }

    @Test(arguments: [120.0, 3600, 12_000])
    func waitingForApprovalProtectsAnIncomingFileWithoutQueuingWork(_ seconds: Double) throws {
        var row = phoneMeeting(duration: seconds)
        let deadline = try #require(row.watchTransferDeadline)
        let before = deadline.addingTimeInterval(-1)
        row.requireProcessingReview("Review the recording before sending it.", at: now)
        var index = LibraryIndex(meetings: [row])
        index.requestStop(row.id)
        index.confirmStop(row.id)
        let data = try JSONEncoder().encode(index)
        var restored = try JSONDecoder().decode(LibraryIndex.self, from: data)
        let waiting = try #require(restored.meetings.first)
        #expect(restored.pendingStops.isEmpty)
        #expect(waiting.watchTransferDeadline == deadline)
        #expect(waiting.awaitingWatchFile(at: before))
        #expect(!waiting.awaitingWatchFile(at: deadline))
        #expect(!waiting.awaitingWatchFile(at: now.addingTimeInterval(-600)))
        #expect(waiting.watchWait(at: before) == nil)
        #expect(waiting.workToResume == nil)
        #expect(!waiting.canStartCloudJob(setup: UUID(), since: row.started))
        let watch = RecordingTrack(id: UUID(), mic: .watch, started: row.started,
                                   duration: seconds, fileName: "watch.aac")
        restored.insert(watch, in: waiting)
        let arrived = try #require(restored.meetings.first)
        #expect(!arrived.awaitingWatchFile(at: before))
        #expect(arrived.watchTransferDeadline == nil)
        #expect(arrived.workToResume == nil)
        #expect(arrived.tracks == row.tracks + [watch])
    }

    @Test func reviewDoesNotAddOrRenewTransferProtection() {
        var row = phoneMeeting()
        row.requireProcessingReview("Needs review", at: now.addingTimeInterval(60))
        #expect(row.watchTransferDeadline == nil)
        #expect(!row.awaitingWatchFile(at: now))
        row.requireProcessingReview("Needs review", at: now)
        #expect(row.watchTransferDeadline == nil)
    }

    @Test func liveOrUnconfirmedCaptureIsStillProtected() {
        var row = phoneMeeting()
        let id = row.id
        var index = LibraryIndex(meetings: [row])
        #expect(!index.canQueueSavedWork(id, watchSession: id))
        #expect(index.canQueueSavedWork(id, watchSession: UUID()))
        row.interrupted = true
        row.watchTransferDeadline = nil
        index = LibraryIndex(meetings: [row], finished: [id])
        #expect(!index.canQueueSavedWork(id, watchSession: id))
        index.meetings[0].tracks = [RecordingTrack(id: UUID(), mic: .watch, started: row.started,
                                                   duration: 120, fileName: "watch.aac")]
        index.requestStop(id)
        #expect(!index.canQueueSavedWork(id, watchSession: id))
        index.deleteMeeting(id)
        #expect(!index.canQueueSavedWork(id, watchSession: id))
    }

    @Test func lateWatchTrackStaysAvailableWithoutReplacingPhoneTranscript() {
        var row = phoneMeeting()
        let id = row.id
        row.transcript = [Quote(offset: 0, text: "Fictional notes")]
        row.sourceTrackID = row.tracks[0].id
        row.pendingWork = .notes
        row.recordTranscriptSource()
        var index = LibraryIndex(meetings: [row])
        index.requestStop(id)
        #expect(index.canQueueSavedWork(id, watchSession: id))
        let watch = RecordingTrack(id: UUID(), mic: .watch, started: row.started,
                                   duration: 125, fileName: "watch.aac")
        index.insert(watch, in: row)
        index.insert(watch, in: row)
        #expect(index.meetings[0].tracks == row.tracks + [watch])
        #expect(index.meetings[0].transcript == row.transcript)
        #expect(index.meetings[0].transcribedOn == .phone)
        #expect(index.meetings[0].workToResume == .notes)
        #expect(index.pendingStops.contains(id))
    }
}
