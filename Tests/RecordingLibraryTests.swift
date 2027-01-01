import Foundation
import Testing
@testable import WaxJotCore

@Suite("Safe recording storage")
struct RecordingLibraryTests {
    func withLibrary(_ work: (RecordingLibrary) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WaxLibrary-\(UUID())")
        let library = RecordingLibrary(folder: directory)
        try library.prepare()
        defer { try? FileManager.default.removeItem(at: directory) }
        try work(library)
    }

    func journal(id: UUID = UUID(), mic: Mic = .watch) -> CaptureJournal {
        let meeting = Meeting(id: id, title: "Planning")
        let track = RecordingTrack(id: UUID(), mic: mic, started: .now, duration: 12, fileName: "../../not-trusted")
        return CaptureJournal(meeting: meeting, track: track)
    }

    @Test func bulkDeletionRetainsOnlyUnsentWatchRemovalsAcrossRelaunch() throws {
        try withLibrary { library in
            let first = journal(mic: .phone)
            let second = journal()
            let keep = journal()
            var index = LibraryIndex()
            for row in [first, second, keep] { index.insert(row.track, in: row.meeting) }
            index.deleteMeeting(first.meeting.id, notifyPeer: true)
            index.deleteMeeting(second.meeting.id, notifyPeer: true)
            try library.write(index, to: library.indexURL)
            // Stop here, before the peer received either ID.
            var reopened = try library.load()
            #expect(reopened.meetings.map(\.id) == [keep.meeting.id])
            #expect(reopened.pendingPeerRemovals == Set([first.meeting.id, second.meeting.id]))
            #expect(reopened.awaitingDeletion == Set([first.track.id, second.track.id]))
            reopened.queuedPeerRemovals([first.meeting.id])
            try library.write(reopened, to: library.indexURL)
            var retried = try library.load()
            #expect(retried.pendingPeerRemovals == Set([second.meeting.id]))
            retried.queuedPeerRemovals([first.meeting.id, second.meeting.id])
            #expect(retried.pendingPeerRemovals.isEmpty)
            #expect(retried.deleted == index.deleted)
            // A deletion received from a peer must never echo back.
            retried.deleteMeeting(keep.meeting.id)
            #expect(retried.pendingPeerRemovals.isEmpty)
        }
    }

    @Test func interruptedCaptureSurvivesRestartAndANewRecording() throws {
        try withLibrary { library in
            let entry = journal()
            let data = Data([7, 5, 4, 3, 1])
            try library.write(entry, to: library.activeURL)
            try data.write(to: library.url(entry.track))
            try library.parkJournal()
            let next = journal()
            try library.write(next, to: library.activeURL)
            let reopened = RecordingLibrary(folder: library.folder)
            let pending = try reopened.pendingRecovery()
            #expect(pending.map(\.track.id) == [entry.track.id])
            #expect(try reopened.readJournal()?.track.id == next.track.id)
            #expect(try Data(contentsOf: reopened.url(entry.track)) == data)
            #expect(reopened.url(entry.track).deletingLastPathComponent().standardizedFileURL ==
                    library.folder.standardizedFileURL)
        }
    }
}

extension RecordingLibraryTests {
    @Test func inaccessibleLibraryRetainsWorkAndReloadsAfterAccessReturns() throws {
        try withLibrary { library in
            let entry = journal(mic: .phone)
            var meeting = entry.meeting
            meeting.tracks = [entry.track]
            meeting.pendingWork = .transcribe(entry.track.id)
            let expected = LibraryIndex(meetings: [meeting])
            try library.write(expected, to: library.indexURL)
            try library.write(entry, to: library.activeURL)
            let fm = FileManager.default
            // A dangling link yields fileExists == false even though the
            // reserved name exists. Never mistake that for a first launch.
            for path in [library.indexURL, library.activeURL] {
                let saved = path.appendingPathExtension("saved")
                try fm.moveItem(at: path, to: saved)
                try fm.createSymbolicLink(at: path, withDestinationURL: path.appendingPathExtension("missing"))
                #expect(!fm.fileExists(atPath: path.path))
                if path == library.indexURL {
                    #expect(throws: CocoaError.self) { try library.load() }
                } else {
                    #expect(throws: CocoaError.self) { try library.readJournal() }
                    #expect(throws: CocoaError.self) { try library.clearJournal() }
                }
                try fm.removeItem(at: path)
                try fm.moveItem(at: saved, to: path)
            }
            let reopened = RecordingLibrary(folder: library.folder)
            #expect(try reopened.load() == expected)
            #expect(try reopened.readJournal()?.track == entry.track)
        }
    }

    @Test func accessDeniedIsNotATransitionToAnEmptyIndex() throws {
        guard geteuid() != 0 else { return } // root bypasses POSIX permissions
        try withLibrary { library in
            let saved = LibraryIndex(meetings: [journal().meeting])
            try library.write(saved, to: library.indexURL)
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: library.indexURL.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: library.indexURL.path) }
            #expect(throws: (any Error).self) { try library.load() }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: library.indexURL.path)
            #expect(try library.load() == saved)
        }
    }

    @Test func onlyAnAbsentIndexStartsANewLibrary() throws {
        try withLibrary { library in
            #expect(try library.load() == LibraryIndex())
            try Data().write(to: library.indexURL)
            #expect(try library.byteCountIfPresent(at: library.indexURL) == 0)
            #expect(throws: DecodingError.self) { try library.load() }
            #expect(try Data(contentsOf: library.indexURL).isEmpty)
            #expect(try library.readJournal() == nil)
        }
    }

    @Test func unavailableRecoveryCannotEraseAnOriginalOrBlockAnUnrelatedDeletion() throws {
        try withLibrary { library in
            let fm = FileManager.default
            let entry = journal()
            let reserved = library.recoveryURL(entry.track.id)
            try library.write(entry, to: library.activeURL)
            try fm.createDirectory(at: reserved, withIntermediateDirectories: false)
            #expect(throws: CocoaError.self) { try library.parkJournal() }
            #expect(throws: CocoaError.self) { try library.pendingRecovery() }
            #expect(try library.pendingRecovery(excluding: [entry.track.id]).isEmpty)
            #expect(try library.readJournal()?.track == entry.track)
            try fm.removeItem(at: reserved)
            try library.parkJournal()
            #expect(try library.pendingRecovery().map(\.track.id) == [entry.track.id])

            let audio = library.url(entry.track)
            #expect(try library.byteCountIfPresent(at: audio) == nil)
            try fm.createDirectory(at: audio, withIntermediateDirectories: false)
            #expect(throws: CocoaError.self) { try library.discard(entry.track) }
            #expect(fm.fileExists(atPath: audio.path))
        }
    }

    @Test func recoveringTwiceCannotDuplicateOrReviveADeletedTrack() {
        let source = journal()
        let id = source.meeting.id
        var index = LibraryIndex()
        let repaired = source.repaired(id: UUID(), duration: 127.25)
        index.insert(repaired, in: source.meeting)
        #expect(!index.needsRecovery(source))
        #expect(index.meetings.first?.duration == 127.25)
        #expect(repaired.originalID == source.track.id)
        #expect(repaired.id != source.track.id)
        #expect(repaired.started == source.track.started)
        index.deleteMeeting(id)
        #expect(!index.needsRecovery(source))
        #expect(index.awaitingDeletion == [source.track.id, repaired.id])
        index.insert(repaired, in: source.meeting)
        #expect(index.meetings.isEmpty)
    }
}
