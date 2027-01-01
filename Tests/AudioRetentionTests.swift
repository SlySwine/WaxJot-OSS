import Foundation
import Testing
@testable import WaxJotCore

@Suite("Local 30-day audio retention")
struct AudioRetentionTests {
    private func temporaryMeeting() -> Meeting {
        var m = Meeting(title: "Budget review")
        for mic in Mic.allCases {
            let id = UUID()
            m.tracks.append(RecordingTrack(id: id, mic: mic, started: Date(), duration: 120,
                fileName: "\(id).aac", originalID: mic == .watch ? UUID() : nil))
        }
        return m
    }

    @Test func transcriptKeepsItsSourceUntilTheRecordingAnniversary() throws {
        var m = temporaryMeeting()
        let original = try #require(m.tracks[0].originalID)
        let expected = Set([original] + m.tracks.map(\.id))
        m.transcript = [Quote(offset: 4.25, text: "Friday")]
        m.sourceTrackID = m.tracks.first?.id
        m.pendingWork = .notes
        m.status = "Writing notes…"
        let setup = UUID()
        m.remoteJob = RemoteJob(setup: setup, source: m.sourceTrackID)
        var index = LibraryIndex(meetings: [m])
        let expiry = m.started.addingTimeInterval(30 * 86_400)
        index.applyRetention(on: .phone, at: expiry.addingTimeInterval(-0.01))
        let kept = try #require(index.meetings.first)
        #expect(kept.tracks == m.tracks)
        #expect(kept.sourceTrackID == m.sourceTrackID)
        #expect(kept.transcribedOn == .watch)
        #expect(kept.remoteJob == RemoteJob(setup: setup))
        #expect(kept.audioExpiry == expiry)
        #expect(!kept.audioRetired && index.awaitingDeletion.isEmpty)
        index.applyRetention(on: .phone, at: expiry)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let text = try #require(restored.meetings.first)
        #expect(text.tracks.isEmpty)
        #expect(text.transcript == m.transcript)
        #expect(text.workToResume == .notes)
        #expect(text.duration == 120)
        #expect(text.recordedOn == [.watch, .phone])
        #expect(text.sourceTrackID == nil)
        #expect(text.transcribedOn == .watch)
        #expect(restored.awaitingDeletion == expected)
        #expect(restored.audioRetired(for: m.id))
        #expect(!restored.needsRecovery(.init(meeting: m, track: m.tracks[0])))
    }

    @Test func lateWatchFileIsPlayableUntilDeletionThenCannotResurrectAudio() throws {
        var m = temporaryMeeting()
        let late = m.tracks.removeFirst()
        m.transcript = [Quote(offset: 1, text: "Saved")]
        var index = LibraryIndex(meetings: [m])
        index.applyRetention(on: .phone)
        index.insert(late, in: m)
        #expect(index.meetings[0].tracks.count == 2)
        #expect(index.meetings[0].recordedOn == [.watch, .phone])
        #expect(index.meetings[0].workToResume == nil)
        #expect(index.meetings[0].transcript == m.transcript)
        index.retireAudio(for: m.id)
        index.finishRemoval(of: index.awaitingDeletion)
        index.insert(late, in: m)
        #expect(index.meetings.first?.tracks.isEmpty == true)
        #expect(index.awaitingDeletion.contains(late.id))
        #expect(index.pendingAudioRemoval(for: m.id).contains(late.id))
        #expect(!index.needsRecovery(.init(meeting: m, track: late)))
        // An ordinary text edit must not requeue a previous source for recognition.
        index.applyRetention(on: .phone)
        #expect(index.meetings.first?.workToResume == nil)
    }

    @Test func keepSurvivesRestartAndUndoUsesOriginalDate() throws {
        var m = temporaryMeeting()
        let expiry = m.standardAudioExpiry
        m.keepAudio = true
        m.transcript = [Quote(offset: 5, text: "Keep the notes")]
        m.notes.summary = "Meeting notes"
        let bytes = try JSONEncoder().encode(LibraryIndex(meetings: [m]))
        var index = try JSONDecoder().decode(LibraryIndex.self, from: bytes)
        index.applyRetention(on: .phone, at: expiry.addingTimeInterval(30_000_000))
        #expect(index.meetings[0].keepAudio == true)
        #expect(index.meetings[0].audioExpiry == nil)
        #expect(index.meetings[0].tracks == m.tracks)
        index.meetings[0].keepAudio = nil
        #expect(index.meetings[0].audioExpiry == expiry)
        index.applyRetention(on: .phone, at: expiry.addingTimeInterval(1))
        #expect(index.meetings[0].audioRetired)
        #expect(index.meetings[0].notes == m.notes)
        #expect(index.meetings[0].transcript == m.transcript)
        #expect(index.meetings[0].audioExpiry == nil)
    }

    @Test func partialWorkBecomesIncompleteTextAtExpiryWithoutAnotherRequest() throws {
        var m = temporaryMeeting()
        m.myNotes = "Owner’s notes"
        m.pendingWork = .transcribe(nil)
        let part = Quote(offset: 1, text: "Keep these words")
        m.remoteJob = RemoteJob(setup: UUID(), source: m.tracks[0].id, count: 2,
                                next: 1, nextStart: 60, words: [part], waitingForReply: true)
        var index = LibraryIndex(meetings: [m])
        index.applyRetention(on: .phone, at: m.standardAudioExpiry)
        let saved = try #require(index.meetings.first)
        #expect(saved.audioRetired && saved.tracks.isEmpty)
        #expect(saved.interrupted == true && saved.transcript == [part])
        #expect(saved.status == "Audio expired. The transcript is incomplete.")
        #expect(saved.transcribedOn == .watch)
        #expect(saved.myNotes == m.myNotes && saved.remoteJob == nil)
        #expect(saved.workToResume == nil)
        #expect(index.pendingAudioRemoval(for: m.id).count == 3)
    }

    @Test func expiredSilenceCannotBecomeATranscript() {
        var m = temporaryMeeting()
        m.remoteJob = RemoteJob(setup: UUID(), source: m.tracks[0].id, count: 2,
                                next: 1, nextStart: 60, words: [Quote(offset: 1, text: "[inaudible]")])
        var index = LibraryIndex(meetings: [m])
        index.applyRetention(on: .phone, at: m.standardAudioExpiry)
        #expect(index.meetings[0].transcript.isEmpty)
        #expect(index.meetings[0].audioRetired)
        #expect(index.meetings[0].remoteJob == nil)
    }

    @Test func oldRetiredRecordsCannotAcquireAudioEvenWithKeepSet() {
        var m = temporaryMeeting()
        let source = m.tracks[0]
        m.keepAudio = true
        m.recordedDuration = 102
        m.tracks.removeAll()
        var index = LibraryIndex(meetings: [m])
        index.applyRetention(on: .phone)
        index.insert(source, in: m)
        #expect(index.meetings[0].tracks.isEmpty)
        #expect(index.meetings[0].keepAudio == nil)
        #expect(index.meetings[0].recordedDuration == 102)
        #expect(index.awaitingDeletion.contains(source.id))
    }

    @Test func unindexedInterruptedRecordingHasADeadlineAndDurableTombstone() throws {
        var m = temporaryMeeting()
        let track = m.tracks[1]
        m.tracks = []
        let journal = CaptureJournal(meeting: m, track: track)
        var index = LibraryIndex()
        #expect(index.audioDeadlines(recovering: [journal])[m.id] == m.standardAudioExpiry)
        index.retireAudio(for: [m.id], recovering: [journal], expired: true)
        let saved = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(saved.audioRetired(for: m.id))
        #expect(saved.pendingAudioRemoval(for: m.id) == [track.id])
        #expect(!saved.needsRecovery(journal))
        #expect(saved.audioDeadlines(recovering: [journal]).isEmpty)
    }

    @Test func keepOnAnInterruptedMemoSurvivesRelaunchAndRepairWithoutRevivingExpiredJournals() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WaxRecovery-\(UUID())")
        let library = RecordingLibrary(folder: folder)
        var index = try library.load()
        defer { try? FileManager.default.removeItem(at: folder) }
        var row = temporaryMeeting()
        let track = row.tracks.removeLast()
        row.tracks.removeAll()
        let pending = CaptureJournal(meeting: row, track: track)
        let deadline = row.standardAudioExpiry
        #expect(throws: (any Error).self) { try library.keepInterrupted(pending) }
        try library.write(pending, to: library.recoveryURL(track.id))
        #expect(throws: (any Error).self) { try library.keepInterrupted(pending, at: deadline) }
        let active = try library.pendingRecovery()
        #expect(index.audioDeadlines(recovering: active)[row.id] == deadline)
        _ = try library.keepInterrupted(pending, at: deadline.addingTimeInterval(-1))
        let reopened = try library.pendingRecovery()
        let kept = try #require(reopened.first)
        #expect(kept.meeting.keepAudio == true)
        #expect(index.audioDeadlines(recovering: reopened).isEmpty)
        index.insert(kept.repaired(id: UUID(), duration: 30), in: kept.meeting)
        index.applyRetention(on: .phone, at: deadline.addingTimeInterval(10))
        #expect(index.meetings.first?.tracks.count == 1 && index.awaitingDeletion.isEmpty)
        index.meetings[0].keepAudio = nil
        #expect(index.audioDeadlines(recovering: reopened)[row.id] == deadline)
        index.applyRetention(on: .phone, at: deadline)
        #expect(index.pendingAudioRemoval(for: row.id).contains(track.id))
    }

    @Test func keepAppliesToLateRecoveryAndOtherMeetingsStillExpire() {
        var m = temporaryMeeting()
        let pending = CaptureJournal(meeting: m, track: m.tracks.removeLast())
        m.keepAudio = true
        let other = temporaryMeeting()
        var index = LibraryIndex(meetings: [m, other])
        let deadlines = index.audioDeadlines(recovering: [pending])
        #expect(deadlines == [other.id: other.standardAudioExpiry])
        index.retireAudio(for: [other.id], recovering: [pending], expired: true)
        #expect(index.meetings[0] == m && index.needsRecovery(pending))
        #expect(index.pendingAudioRemoval(for: m.id).isEmpty)
    }

    @Test func notesInFlightKeepTheirCheckpointAcrossEarlyRemoval() {
        var m = temporaryMeeting()
        m.pendingWork = .notes
        m.transcript = [Quote(offset: 0, text: "One transcript")]
        m.remoteJob = RemoteJob(setup: UUID(), waitingForReply: true)
        var index = LibraryIndex(meetings: [m])
        index.retireAudio(for: [m.id], recovering: [], expired: false)
        #expect(index.meetings[0].remoteJob == m.remoteJob)
        #expect(index.meetings[0].workToResume == .notes)
        #expect(index.meetings[0].transcript == m.transcript)
    }

    @Test func failedRecognitionKeepsOnlyUntranscribedWorkAvailableForRetry() {
        var m = temporaryMeeting()
        m.status = "Couldn’t finish transcription"
        var index = LibraryIndex(meetings: [m])
        index.applyRetention(on: .phone)
        #expect(index.meetings == [m])
        #expect(index.awaitingDeletion.isEmpty)
        #expect(!index.audioRetired(for: m.id))
        index.retireAudio(for: m.id)
        #expect(index.audioRetired(for: m.id))
        #expect(index.awaitingDeletion.count == 3)
        #expect(index.meetings.first?.tracks.isEmpty == true)
    }

    @Test func phoneForgetsOnlyConfirmedOrExpiredCancellationTitles() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let confirmed = Preset(title: "Confirmed cancellation", start: now, end: now.addingTimeInterval(60),
                               cancelled: true, acknowledged: true, microphones: .watch,
                               prepareEarly: true, iPhoneBackup: true)
        let expired = Preset(title: "Expired cancellation", start: now.addingTimeInterval(-60), end: now,
                             cancelled: true, microphones: .both)
        let pending = Preset(title: "Waiting for the Watch", start: now.addingTimeInterval(-60),
                             end: now.addingTimeInterval(0.001), cancelled: true, microphones: .watch)
        let past = Preset(title: "Visible history", start: expired.start, end: expired.end, acknowledged: true)
        let current = Preset(title: "Active booking", start: now, end: confirmed.end, acknowledged: true)
        let recording = Meeting(id: expired.id, title: "Saved recording", started: expired.start)
        var index = LibraryIndex(meetings: [recording], presets: [confirmed, expired, pending, past, current],
                                 finished: [expired.id])
        var expected = index
        expected.presets[0].title = ""
        expected.presets[1].title = ""
        index.applyRetention(on: .phone, at: now)
        #expect(index == expected)
    }

    @Test func redactedCancellationRejectsOldBookingAndDuplicateAfterRestart() throws {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let original = Preset(title: "Former booking", start: now.addingTimeInterval(60),
                              end: now.addingTimeInterval(120), revision: now, acknowledged: true,
                              microphones: .watch, prepareEarly: true)
        var index = LibraryIndex(presets: [original])
        var draft = original
        draft.title = "New booking"
        draft.start.addTimeInterval(3600)
        draft.end.addTimeInterval(3600)
        let edit = index.scheduleEdit(draft, at: now.addingTimeInterval(1))
        let cancellation = try #require(edit.cancelled)
        _ = index.merge(cancellation)
        _ = index.merge(edit.saved)
        let row = try #require(index.presets.firstIndex(where: { $0.id == cancellation.id }))
        index.presets[row].acknowledged = true
        index.applyRetention(on: .phone, at: now.addingTimeInterval(2))

        let data = try JSONEncoder().encode(index)
        var restored = try JSONDecoder().decode(LibraryIndex.self, from: data)
        #expect(restored.presets.first(where: { $0.id == original.id })?.title == "")
        #expect(restored.revision(for: original.id) == cancellation.revision)
        _ = restored.merge(original)
        _ = restored.merge(cancellation)
        #expect(restored == index)
        #expect(restored.presets.contains(edit.saved))
        #expect(!Admission.canStart(original, at: original.start, index: restored, automatic: true, device: .watch))
    }

    @Test func earlierReceiptCannotRetireTheTimerThatIsStillFinishing() throws {
        let now = Date()
        let previous = temporaryMeeting()
        let finishing = Preset(title: "Finishing", start: now.addingTimeInterval(-12), end: now,
                               microphones: .watch, prepareEarly: true)
        let missed = Preset(title: "Missed", start: now.addingTimeInterval(-90), end: now.addingTimeInterval(-60))
        var index = LibraryIndex(meetings: [previous], presets: [missed, finishing], finished: [previous.id])
        index.applyRetention(on: .watch, at: now, preservingTimer: finishing.id)
        #expect(index.meetings.isEmpty)
        #expect(index.presets == [finishing])
        let replay = index.merge(missed)
        #expect(!replay)
        index.applyRetention(on: .watch, at: now.addingTimeInterval(1))
        #expect(index.presets.isEmpty)
    }

    @Test func watchRetainsOnlyUnacknowledgedTracksAndThenForgetsMeeting() throws {
        var m = temporaryMeeting()
        m.tracks.removeLast()
        let track = m.tracks[0]
        let original = try #require(track.originalID)
        let ended = Preset(id: m.id, title: "Private", start: .distantPast, end: .now)
        var index = LibraryIndex(meetings: [m], presets: [ended], finished: [m.id], pending: [track.id])
        index.applyRetention(on: .watch)
        #expect(index.meetings.first?.tracks == [track])
        #expect(index.awaitingDeletion.isEmpty)
        index.pending.remove(track.id)
        index.applyRetention(on: .watch)
        #expect(index.meetings.isEmpty)
        #expect(index.presets.isEmpty)
        #expect(index.awaitingDeletion == [track.id, original])
        #expect(index.finished.contains(m.id))
    }
}
