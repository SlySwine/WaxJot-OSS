import Foundation
import Testing
@testable import WaxJotCore

@Suite("Transcription source and cleanup checkpoints")
struct ProcessingCheckpointTests {
    // Structural ADTS test packets, with no microphone or model dependency.
    private let packet = Data([0xff, 0xf1, 0x54, 0x40, 0x01, 0x1f, 0xfc, 0x00])

    private func fixture(_ body: (RecordingLibrary, Meeting, RecordingTrack, RemoteJob) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = RecordingLibrary(folder: folder)
        try library.prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID()
        let track = RecordingTrack(id: id, mic: .watch, started: Date(), duration: 0.032, fileName: "\(id).aac")
        try packet.write(to: library.url(track))
        var job = RemoteJob(setup: UUID(), automatic: true)
        let meeting = Meeting(title: "Fixture", tracks: [track], pendingWork: .transcribe(nil), remoteJob: job)
        try job.bindSource(track, in: meeting, library: library)
        job.duration = track.duration
        job.count = 1
        job.waitingForReply = true
        try job.validateSource(in: meeting, library: library)
        try body(library, meeting, track, job)
    }

    private func answered(_ request: RemoteJob) -> RemoteJob {
        var job = request
        job.next = 1
        job.nextStart = job.duration
        job.words = [Quote(offset: 0, text: "Friday")]
        job.waitingForReply = false
        return job
    }

    @Test func phoneSignalMigrationPreservesPaidIdentityAndNeverRedirectsASilentResume() throws {
        try fixture { library, _, watch, _ in
            let id = UUID()
            let phone = RecordingTrack(id: id, mic: .phone, started: watch.started, duration: watch.duration,
                                       fileName: "\(id).aac")
            try packet.write(to: library.url(phone))
            var job = RemoteJob(setup: UUID(), automatic: true)
            var row = Meeting(title: "Resume", started: phone.started, tracks: [phone, watch],
                              pendingWork: .transcribe(nil), remoteJob: job)
            try job.bindSource(phone, in: row, library: library)
            job.duration = phone.duration
            job.count = 2
            job = answered(job)
            row.remoteJob = job
            let pending = LibraryIndex(meetings: [row])
            var usable = pending
            usable.recordAudioSignals([(phone, true)], in: row.id)
            let verified = try #require(usable.meetings.first)
            let migrated = try #require(verified.remoteJob)
            #expect(migrated.next == 1 && migrated.words == job.words)
            #expect(migrated.canResume(in: verified, library: library))
            #expect(!verified.needsSignalCheck)
            var silent = pending
            silent.recordAudioSignals([(phone, false)], in: row.id)
            let held = try #require(silent.meetings.first)
            #expect(held.remoteJob?.source == phone.id && held.remoteJob?.next == 1)
            #expect(held.workToResume == nil && held.candidates == [watch])
            #expect(!held.canStartCloudJob(setup: job.setup, since: .distantPast))
            #expect(held.remoteJob?.canResume(in: held, library: library) == false)
            #expect(held.audioRetry(setup: job.setup, using: watch.id, library: library) == .startOver)
            try (packet + packet).write(to: library.url(phone))
            #expect(!migrated.canResume(in: verified, library: library))
        }
    }

    @Test func watchSignalCheckProtectsPaidSourceAndRejectsStaleResultsAfterReplacement() throws {
        try fixture { library, initial, watch, request in
            var row = initial
            row.remoteJob = answered(request)
            let phone = RecordingTrack(id: UUID(), mic: .phone, started: watch.started,
                                       duration: watch.duration, fileName: "peer.aac", noSignal: false)
            row.tracks.append(phone)
            for signal: Bool? in [false, nil] {
                var pending = LibraryIndex(meetings: [row])
                pending.recordAudioSignals([(watch, signal)], in: row.id)
                let saved = try #require(pending.meetings.first)
                #expect(saved.remoteJob?.source == watch.id && saved.remoteJob?.next == 1)
                #expect(saved.workToResume == nil && saved.status.contains("Watch"))
                #expect(!saved.canStartCloudJob(setup: request.setup, since: .distantPast))
                #expect(saved.audioRetry(setup: request.setup, using: phone.id, library: library) == .startOver)
            }
            var pending = LibraryIndex(meetings: [row])
            pending.recordAudioSignals([(watch, true)], in: row.id)
            let migrated = try #require(pending.meetings.first)
            #expect(migrated.remoteJob?.canResume(in: migrated, library: library) == true)
            var replacement = watch
            replacement.duration *= 2
            pending.meetings[0].tracks[0] = replacement
            let changed = pending.meetings[0].holdChangedSource(watch.id)
            #expect(changed)
            pending.recordAudioSignals([(watch, false), (replacement, true)], in: row.id)
            let held = try #require(pending.meetings.first)
            #expect(held.tracks.first?.noSignal == false && !held.hasSilentWatchTrack)
            #expect(held.workToResume == nil && held.remoteJob?.source == watch.id)
            #expect(!held.canStartCloudJob(setup: request.setup, since: .distantPast))
        }
    }

    @Test func longerWatchPrefixInvalidatesInFlightAndDurableWork() throws {
        try fixture { library, initial, track, request in
            var current = initial
            current.remoteJob = request
            let incoming = library.folder.appendingPathComponent("incoming")
            try (packet + packet).write(to: incoming)
            let verified = try IncomingAudio.prepare(incoming, to: library.url(track))
            try verified.install()
            let result = answered(request)
            // An install may be durable even if the index write fails.
            #expect(throws: AstraOutput.Failure.changed) {
                try result.validateSource(in: current, library: library)
            }
            current.tracks[0].duration = verified.duration
            let paused = current.holdChangedSource(track.id)
            #expect(paused)
            try library.write(LibraryIndex(meetings: [current]), to: library.indexURL)
            let saved = try #require(try library.load().meetings.first)
            let held = try #require(saved.remoteJob)
            #expect(saved.workToResume == nil)
            #expect(!saved.audioRetired && held.words.isEmpty && held.next == 0)
            #expect(held.waitingForReply && held.source == track.id)
            #expect(!saved.canStartCloudJob(setup: held.setup, since: .distantPast))
            #expect(!held.canResume(in: saved, library: library))
            #expect(try Data(contentsOf: library.url(track)) == packet + packet)

            var confirmed = saved
            var fresh = RemoteJob(setup: held.setup)
            confirmed.remoteJob = fresh
            confirmed.pendingWork = .transcribe(track.id)
            try fresh.bindSource(confirmed.tracks[0], in: confirmed, library: library)
            #expect(fresh.sourceSnapshot?.bytes == Int64(packet.count * 2))
        }
    }

    @Test func lateSecondMicDoesNotChangePaidSourceOrRepeatApproval() throws {
        try fixture { library, initial, track, request in
            var current = initial
            current.remoteJob = request
            let second = RecordingTrack(id: UUID(), mic: .phone, started: Date(), duration: 9, fileName: "other")
            current.tracks.append(second)
            let paused = current.holdChangedSource(second.id)
            #expect(!paused)
            let result = answered(request)
            try result.validateSource(in: current, library: library)
            current.remoteJob = result
            try library.write(LibraryIndex(meetings: [current]), to: library.indexURL)
            let saved = try #require(try library.load().meetings.first)
            try saved.validateTranscription(from: initial, trackID: track.id, library: library)
            #expect(throws: AstraOutput.Failure.changed) {
                try saved.validateTranscription(from: initial, trackID: second.id, library: library)
            }
            var completed = saved
            completed.pendingWork = .notes
            completed.transcript = result.words
            var index = LibraryIndex(meetings: [completed])
            index.retireAudio(for: completed.id)
            let text = index.meetings[0]
            #expect(text.remoteJob == RemoteJob(setup: request.setup))
            try text.remoteJob?.validateSource(in: text, library: library)
            #expect(index.pendingAudioRemoval(for: text.id) == [track.id, second.id])
        }
    }

    @Test func replacementAfterLastPartCannotRetireEvenAnEqualLengthFile() throws {
        try fixture { library, initial, track, request in
            var current = initial
            current.remoteJob = answered(request)
            try current.validateTranscription(from: initial, trackID: track.id, library: library)
            #expect(current.audioRetry(setup: request.setup, library: library) == .resume(track.id))
            try packet.write(to: library.url(track), options: .atomic)
            #expect(current.audioRetry(setup: request.setup, library: library) == .startOver)
            #expect(throws: AstraOutput.Failure.changed) {
                try current.validateTranscription(from: initial, trackID: track.id, library: library)
            }
            #expect(!current.audioRetired && current.tracks == [track])
        }
    }

    @Test func retryDisclosesRestartWhenSwitchingMicrophonesOrSettings() throws {
        try fixture { library, initial, track, request in
            var row = initial
            let phone = RecordingTrack(id: UUID(), mic: .phone, started: track.started, duration: 1, fileName: "phone")
            row.tracks.append(phone)
            #expect(row.audioRetry(setup: request.setup, library: library) == .transcribe)
            row.remoteJob = request
            #expect(row.audioRetry(setup: request.setup, using: track.id, library: library) == .resume(track.id))
            #expect(row.audioRetry(setup: request.setup, using: phone.id, library: library) == .startOver)
            #expect(row.audioRetry(setup: UUID(), using: track.id, library: library) == .startOver)
            row.remoteJob = answered(request)
            row.remoteJob?.words = []
            #expect(row.audioRetry(setup: request.setup, library: library) == .startOver)
        }
    }

    @Test func heldSourceAndInFlightReplyAreNeverComplete() throws {
        try fixture { library, initial, track, request in
            var current = initial
            current.remoteJob = request
            #expect(throws: AstraOutput.Failure.changed) {
                try current.validateTranscription(from: initial, trackID: track.id, library: library)
            }
            current.remoteJob = answered(request)
            current.tracks[0].fileName = "different"
            #expect(throws: AstraOutput.Failure.changed) {
                try current.validateTranscription(from: initial, trackID: track.id, library: library)
            }
            let paused = current.holdChangedSource(track.id)
            #expect(paused)
            #expect(current.remoteJob?.words.isEmpty == true && current.workToResume == nil)
            var manual = initial
            manual.remoteJob?.automatic = false
            let held = manual.holdChangedSource(track.id)
            #expect(held)
            #expect(manual.workToResume == nil)
        }
    }

    @Test func compatibleLegacyCheckpointUpgradesWithoutRebilling() throws {
        try fixture { library, initial, track, request in
            var old = answered(request)
            old.sourceSnapshot = nil
            var meeting = initial
            meeting.remoteJob = old
            var restored = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
            var resumed = try #require(restored.remoteJob)
            #expect(resumed.canResume(in: restored, library: library))
            try resumed.bindSource(track, in: restored, library: library)
            #expect(resumed.sourceSnapshot == request.sourceSnapshot)
            #expect(resumed.next == resumed.count && resumed.words == old.words)
            restored.tracks[0].duration += 0.032
            #expect(!old.canResume(in: restored, library: library))
        }
    }

    @Test func cleanupFailureBlocksOnlyItsOwnMeetingAndRetrySurvivesRelaunch() throws {
        try fixture { library, initial, track, _ in
            var first = initial
            let original = UUID()
            first.tracks[0].originalID = original
            first.transcript = [Quote(offset: 0, text: "Keep this")]
            first.pendingWork = .notes
            let interrupted = UUID()
            let second = Meeting(title: "Other", transcript: [Quote(offset: 0, text: "Unrelated")])
            var index = LibraryIndex(meetings: [first, second])
            index.retireAudio(for: first.id, including: [interrupted])
            try library.write(index, to: library.indexURL)
            var restored = try library.load()
            restored.applyRetention(on: .phone)
            #expect(restored.pendingAudioRemoval(for: first.id) == [track.id, original, interrupted])
            #expect(restored.pendingAudioRemoval(for: second.id).isEmpty)
            try library.removeRetiredAudio(track.id)
            try library.removeRetiredAudio(track.id) // replay after crash between unlink and index write
            try library.removeRetiredAudio(original)
            restored.finishRemoval(of: [track.id, original])

            let marker = library.recoveryURL(interrupted)
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
            #expect(throws: POSIXError.self) { try library.removeRetiredAudio(interrupted) }
            #expect(FileManager.default.fileExists(atPath: marker.path))
            try library.write(restored, to: library.indexURL)
            var reloaded = try library.load()
            #expect(reloaded.pendingAudioRemoval(for: first.id) == [interrupted])
            #expect(reloaded.pendingAudioRemoval(for: second.id).isEmpty)
            #expect(reloaded.meetings[0].transcript == first.transcript)

            try FileManager.default.removeItem(at: marker)
            try Data().write(to: marker)
            try library.removeRetiredAudio(interrupted)
            reloaded.finishRemoval(of: [interrupted])
            #expect(reloaded.awaitingDeletion.isEmpty && reloaded.retiringAudio == nil)
            #expect(!FileManager.default.fileExists(atPath: marker.path))
        }
    }
}
