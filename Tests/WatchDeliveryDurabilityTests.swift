import Foundation
import Testing
@testable import WaxJotCore

@Suite("Watch audio through interrupted transfers")
struct WatchDeliveryDurabilityTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    // Two distinguishable mono ADTS packets. These exercise storage, not acoustic fidelity.
    private let first = Data([0xff, 0xf9, 0x54, 0x60, 0x01, 0x60, 0x00, 0x00, 0xcc, 0, 7])
    private let second = Data([0xff, 0xf9, 0x54, 0x60, 0x01, 0x60, 0x00, 0x00, 0xd0, 0, 7])

    private func withLibrary(_ body: (RecordingLibrary) throws -> Void) throws {
        let library = RecordingLibrary(folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try library.prepare()
        defer { try? FileManager.default.removeItem(at: library.folder) }
        try library.write(LibraryIndex(), to: library.indexURL)
        try body(library)
    }

    @Test(arguments: [0, 12_000])
    func interruptedRepairSurvivesSameLengthSourceReplacement(leadingPackets: Int) throws {
        try withLibrary { library in
            let track = RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0, fileName: "unused")
            let entry = CaptureJournal(meeting: Meeting(title: "Interrupted", started: start), track: track)
            let original = library.url(track)
            try library.write(entry, to: library.recoveryURL(track.id))
            // Also put the mismatch beyond the first 128 KiB read.
            var prefix = Data()
            for _ in 0..<leadingPackets { prefix.append(first) }
            let saved = prefix + first + second + first.prefix(6)
            try saved.write(to: original)
            let repair = entry.repaired(id: UUID(), duration: Double(leadingPackets + 2) * 0.032)
            let target = library.url(repair)
            let marker = library.publicationURL(repair.id)
            try AudioIntegrity.copyCompletePrefix(from: original, to: target)
            let copy = AudioPublication(meeting: entry.meeting.id, target: repair.id, original: track.id,
                                        identity: try IncomingAudio.Identity(target))
            try library.write(copy, to: marker)

            // Crash after installing the repair but before publishing its index row.
            // The source now has different payload bytes at the same path and length.
            let changed = prefix + second + second + first.prefix(6)
            try changed.write(to: original, options: .atomic)
            let reopened = RecordingLibrary(folder: library.folder)
            #expect(try !reopened.reconcilePublications(in: reopened.load()))
            #expect(try Data(contentsOf: original) == changed)
            #expect(try reopened.byteCountIfPresent(at: marker) != nil)
            #expect(try Data(contentsOf: target) == prefix + first + second)

            // Once the original is restored, the uncommitted copy is disposable.
            try saved.write(to: original, options: .atomic)
            #expect(try reopened.reconcilePublications(in: reopened.load()))
            #expect(try reopened.byteCountIfPresent(at: marker) == nil)
            #expect(try reopened.byteCountIfPresent(at: target) == nil)
            #expect(try Data(contentsOf: original) == saved)
            #expect(try reopened.pendingRecovery().first?.track.id == track.id)
        }
    }

    @Test func cancelledBookingWithPendingFileDoesNotInvalidateReplacement() throws {
        try withLibrary { watch in
            let old = Preset(title: "Earlier", start: start, end: start.addingTimeInterval(60),
                             revision: start.addingTimeInterval(-300), microphones: .watch)
            var phone = LibraryIndex(presets: [old])
            var moved = old
            moved.start.addTimeInterval(600)
            moved.end.addTimeInterval(600)
            let change = phone.scheduleEdit(moved, at: start.addingTimeInterval(-30))
            let cancel = try #require(change.cancelled)
            _ = phone.merge(cancel)
            _ = phone.merge(change.saved)

            // The offline Watch captured the original slot before learning of the edit.
            let file = RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0.064, fileName: "unused")
            let row = Meeting(id: old.id, title: old.title, started: start, tracks: [file])
            try (first + second).write(to: watch.url(file))
            var index = LibraryIndex(meetings: [row], presets: [old], finished: [old.id], pending: [file.id])
            _ = index.merge(change.saved)
            index.applyRetention(on: .watch, at: old.end)
            try watch.write(index, to: watch.indexURL)

            var reopened = try watch.load()
            #expect(reopened.pending == [file.id])
            #expect(reopened.awaitingDeletion.isEmpty)
            #expect(try Data(contentsOf: watch.url(file)) == first + second)
            #expect(!Admission.canStart(old, at: old.start, index: reopened, automatic: true, device: .watch))
            #expect(Admission.canStart(change.saved, at: moved.start, index: reopened, automatic: true, device: .watch))

            // Duplicated delivery and an old Stop cannot close the new slot.
            for _ in 0..<2 {
                phone.insert(file, in: row)
                phone.requestStop(row.id)
            }
            #expect(phone.meetings.count == 1)
            #expect(phone.meetings.first?.tracks == [file])
            #expect(phone.pendingStops == [old.id])
            #expect(Admission.canStart(change.saved, at: moved.start, index: phone, automatic: true, device: .watch))
            reopened.pending.remove(file.id)
            reopened.applyRetention(on: .watch, at: moved.start)
            #expect(reopened.meetings.isEmpty)
            #expect(reopened.awaitingDeletion == [file.id])
            #expect(Admission.canStart(change.saved, at: moved.start, index: reopened, automatic: true, device: .watch))
        }
    }

    @Test func receiptReplayDuringCleanupKeepsUnacknowledgedAudioAndItsOriginal() throws {
        try withLibrary { watch in
            let row = Meeting(title: "Interrupted", started: start)
            let raw = RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0, fileName: "unused")
            let entry = CaptureJournal(meeting: row, track: raw)
            let repair = entry.repaired(id: UUID(), duration: 0.064)
            let other = RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0.032, fileName: "unused")
            try (first + second + first.prefix(6)).write(to: watch.url(raw))
            try (first + second).write(to: watch.url(repair))
            try first.write(to: watch.url(other))
            var index = LibraryIndex(pending: [repair.id, other.id])
            index.insert(repair, in: row)
            index.insert(other, in: row)

            // The phone acknowledged only the second file. The Watch restarted
            // between unlinking the bytes and recording successful cleanup.
            index.pending.remove(other.id)
            index.applyRetention(on: .watch, at: start)
            try watch.write(index, to: watch.indexURL)
            try watch.removeRetiredAudio(other.id)
            var replay = try watch.load()
            replay.pending.remove(other.id)
            replay.applyRetention(on: .watch, at: start.addingTimeInterval(31 * 86_400))
            #expect(replay.awaitingDeletion == [other.id])
            try watch.removeRetiredAudio(other.id)
            replay.finishRemoval(of: [other.id])
            #expect(replay.pending == [repair.id])
            #expect(replay.meetings.first?.tracks == [repair])
            try IncomingAudio.verifyRepair(watch.url(repair), from: watch.url(raw))

            replay.pending.remove(repair.id)
            replay.applyRetention(on: .watch, at: start.addingTimeInterval(31 * 86_400))
            try watch.write(replay, to: watch.indexURL)
            let cleared = try watch.load()
            #expect(cleared.meetings.isEmpty)
            #expect(cleared.pending.isEmpty)
            #expect(cleared.awaitingDeletion == [repair.id, raw.id])
            #expect(!cleared.needsRecovery(entry))
        }
    }
}
