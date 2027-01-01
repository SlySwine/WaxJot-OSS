import Foundation
import Testing
@testable import WaxJotCore

@Suite("Delayed Watch recordings and automatic approval")
struct ProcessingConsentLateArrivalTests {
    private let setup = UUID()
    private let cutoff = Date(timeIntervalSinceReferenceDate: 1_200)

    private func track(_ mic: Mic, after seconds: TimeInterval) -> RecordingTrack {
        let id = UUID()
        return RecordingTrack(id: id, mic: mic, started: cutoff.addingTimeInterval(seconds),
                              duration: 100, fileName: "\(id).aac")
    }

    private func merge(_ phone: RecordingTrack, _ watch: RecordingTrack,
                       selected: UUID? = nil) throws -> Meeting {
        let initial = Meeting(title: "Fixture", started: phone.started, tracks: [phone],
                              pendingWork: .transcribe(nil),
                              remoteJob: RemoteJob(setup: setup, automatic: true, source: selected))
        #expect(initial.canStartCloudJob(setup: setup, since: cutoff))
        var index = LibraryIndex()
        index.meetings = [initial]
        index.insert(watch, in: Meeting(id: initial.id, title: "Peer", started: watch.started))
        let saved = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let meeting = try #require(saved.meetings.first)
        #expect(meeting.remoteJob?.automatic == true)
        #expect(meeting.started == min(phone.started, watch.started))
        #expect(meeting.tracks == [phone, watch])
        return meeting
    }

    @Test func automaticApprovalCannotExpandToEarlierAudioAfterRelaunch() throws {
        var row = try merge(track(.phone, after: 1), track(.watch, after: -1))
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff))
        #expect(!row.canStartCloudJob(setup: setup, since: nil))
        row.remoteJob?.automatic = false
        #expect(row.canStartCloudJob(setup: setup, since: cutoff))
        #expect(!row.canStartCloudJob(setup: UUID(), since: cutoff))
        row.remoteJob?.waitingForReply = true
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff))
    }

    @Test func aTrackAtTheExactCutoffRemainsEligible() throws {
        let row = try merge(track(.phone, after: 1), track(.watch, after: 0))
        #expect(row.canStartCloudJob(setup: setup, since: cutoff))
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff.addingTimeInterval(0.001)))
    }

    @Test func aLockedSourceCanOnlyResumeTheEligibleMicrophone() throws {
        let phone = track(.phone, after: 1)
        let watch = track(.watch, after: -1)
        var row = try merge(phone, watch, selected: phone.id)
        #expect(row.canStartCloudJob(setup: setup, since: cutoff))
        #expect(!row.canStartCloudJob(setup: setup, since: nil))
        row.pendingWork = .transcribe(watch.id)
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff))
        row.remoteJob?.source = watch.id
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff))
        row.remoteJob?.source = UUID()
        #expect(!row.canStartCloudJob(setup: setup, since: cutoff))
    }
}
