import Foundation
import Testing
@testable import WaxJotCore

@Suite("Watch file after Stop")
struct WatchArrivalTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func track(_ mic: Mic) -> RecordingTrack {
        let id = UUID()
        return .init(id: id, mic: mic, started: now.addingTimeInterval(-3600),
                     duration: 3600, fileName: "\(id).aac")
    }
    func pending(_ confirmed: Bool = true, duration: TimeInterval = 3600) -> Meeting {
        var meeting = Meeting(title: "Dual", tracks: [track(.phone)], pendingWork: .transcribe(nil))
        meeting.allowWatchTransfer(confirmed: confirmed, duration: duration, now: now)
        return meeting
    }

    @Test func requiresConfirmedWatchAndBoundedDuration() {
        #expect(pending(false).watchWait(at: now) == nil)
        #expect(pending(duration: 5).watchWait(at: now) == 60)
        #expect(pending().watchWait(at: now) == 120)
        #expect(pending(duration: 9 * 3600).watchWait(at: now) == 300)
        #expect(pending(duration: .infinity).watchWait(at: now) == nil)
        #expect(pending().watchWait(at: now.addingTimeInterval(-600)) == nil)
    }

    @Test func deadlineSurvivesRestartAndIsNotRenewedByAnotherStop() throws {
        let data = try JSONEncoder().encode(pending())
        var restored = try JSONDecoder().decode(Meeting.self, from: data)
        let later = now.addingTimeInterval(115)
        restored.allowWatchTransfer(confirmed: true, duration: 18000, now: later)
        #expect(restored.watchWait(at: later) == 5)
        #expect(restored.watchWait(at: later.addingTimeInterval(5)) == nil)
        #expect(restored.workToResume == .transcribe(nil))
    }

    @Test func deliveryResumesExactlyTheMeetingThatReceivedAudio() throws {
        let a = pending(), b = pending()
        var index = LibraryIndex(meetings: [a,b])
        let watch = track(.watch)
        index.insert(watch, in: a)
        index.insert(watch, in: a)
        let received = try #require(index.meetings.first { $0.id == a.id })
        #expect(received.watchWait(at: now) == nil)
        #expect(received.candidates == a.tracks + [watch])
        #expect(index.meetings.first { $0.id == b.id }?.watchWait(at: now) == 120)
    }

    @Test func earlierWatchArrivalDoesNotDelayOrDropEitherTrack() {
        let phone = pending()
        let watch = track(.watch)
        var index = LibraryIndex()
        var peer = phone
        peer.watchTransferDeadline = nil
        index.insert(watch, in: peer)
        index.insert(phone.tracks[0], in: phone)
        #expect(index.meetings.first?.watchWait(at: now) == nil)
        #expect(index.meetings.first?.candidates == [watch] + phone.tracks)
    }

    @Test func pinnedOrCheckpointedSourceDoesNotWait() {
        var meeting = pending()
        let phone = meeting.tracks[0]
        meeting.pendingWork = .transcribe(phone.id)
        #expect(meeting.watchWait(at: now) == nil)
        meeting.tracks.append(track(.watch))
        #expect(meeting.candidates == [phone])
        meeting = pending()
        meeting.remoteJob = RemoteJob(setup: UUID(), automatic: true, source: meeting.tracks[0].id)
        #expect(meeting.watchWait(at: now) == nil)
        meeting.remoteJob = nil
        meeting.pendingWork = nil
        #expect(meeting.watchWait(at: now) == nil)
    }

    @Test func retirementOnlyKeepsSourceLabelAndLateAudioCannotRestartWork() throws {
        var meeting = pending()
        let watch = track(.watch)
        meeting.tracks.append(watch)
        meeting.sourceTrackID = watch.id
        meeting.transcript = [Quote(offset: 0, text: "Sample")]
        var index = LibraryIndex(meetings: [meeting])
        index.retireAudio(for: meeting.id)
        let retired = try #require(index.meetings.first)
        #expect(retired.transcribedOn == .watch)
        #expect(retired.sourceTrackID == nil && retired.watchTransferDeadline == nil)
        #expect(retired.tracks.isEmpty && retired.workToResume == nil)
        let late = track(.watch)
        index.insert(late, in: meeting)
        #expect(index.meetings == [retired])
        #expect(index.pendingAudioRemoval(for: meeting.id).contains(late.id))
    }
}
