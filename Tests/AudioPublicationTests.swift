import Foundation
import Testing
@testable import WaxJotCore

@Suite("Publishing verified audio across restarts")
struct AudioPublicationTests {
    private let packet = Data([0xff, 0xf1, 0x54, 0x40, 0x01, 0x1f, 0xfc, 0x00])
    private let fm = FileManager.default

    private func fixture(_ body: (RecordingLibrary, CaptureJournal, RecordingTrack) throws -> Void) throws {
        let library = RecordingLibrary(folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try library.prepare()
        defer { try? fm.removeItem(at: library.folder) }
        try library.write(LibraryIndex(), to: library.indexURL)
        let source = RecordingTrack(id: UUID(), mic: .watch, started: .now, duration: 1, fileName: "unused")
        let journal = CaptureJournal(meeting: Meeting(title: "Fixture"), track: source)
        try body(library, journal, journal.repaired(id: UUID(), duration: 1))
    }

    @Test func failedWriteRollsBackOnlyTheVerifiedHandoff() throws {
        try fixture { library, entry, track in
            let temp = library.folder.appendingPathComponent("handoff")
            let target = library.url(track)
            try packet.write(to: temp)
            let incoming = try IncomingAudio.prepare(temp, to: target)
            let marker = library.publicationURL(track.id)
            let copy = AudioPublication(meeting: entry.meeting.id, target: track.id, original: nil,
                                        identity: try #require(incoming.newFileIdentity))
            #expect(throws: (any Error).self) {
                try library.publish(copy, index: LibraryIndex()) {
                    #expect(fm.fileExists(atPath: marker.path))
                    try incoming.install()
                } commit: {
                    #expect(fm.fileExists(atPath: target.path))
                    return false
                }
            }
            #expect(!fm.fileExists(atPath: marker.path))
            #expect(!fm.fileExists(atPath: target.path))

            // Replacing a local prefix, even one with no current index row,
            // can never be treated as publishing a disposable new file.
            try packet.write(to: target)
            try (packet + packet).write(to: temp)
            let existing = try IncomingAudio.prepare(temp, to: target)
            #expect(existing.newFileIdentity == nil)
            #expect(throws: (any Error).self) {
                try library.publish(copy, index: LibraryIndex(), install: existing.install) { true }
            }
            #expect(try Data(contentsOf: target) == packet)
        }
    }

    @Test(arguments: [false, true])
    func crashBeforeOrAfterIndexWrite(committed: Bool) throws {
        try fixture { library, entry, track in
            let staged = library.repairStagingURL(track.id)
            let target = library.url(track)
            let original = library.url(entry.track)
            let marker = library.publicationURL(track.id)
            try (packet + Data([1])).write(to: original)
            try library.write(entry, to: library.recoveryURL(entry.track.id))
            try packet.write(to: staged)
            let copy = AudioPublication(meeting: entry.meeting.id, target: track.id, original: entry.track.id,
                                        identity: try IncomingAudio.Identity(staged))
            try library.write(copy, to: marker)
            try fm.moveItem(at: staged, to: target)
            if committed {
                var index = LibraryIndex()
                index.insert(track, in: entry.meeting)
                try library.write(index, to: library.indexURL)
            }
            let reopened = RecordingLibrary(folder: library.folder)
            for _ in 0..<2 {
                let index = try reopened.load()
                #expect(try reopened.reconcilePublications(in: index))
                #expect(!fm.fileExists(atPath: marker.path))
                #expect(fm.fileExists(atPath: target.path) == committed)
                #expect(index.needsRecovery(entry) == !committed)
                #expect(try Data(contentsOf: original) == packet + Data([1]))
            }
        }
    }

    @Test func crashDuringInstallOrBeforeRename() throws {
        try fixture { library, entry, track in
            let incoming = library.url(entry.track)
            let scratch = library.repairStagingURL(track.id)
            try packet.write(to: incoming)
            try packet.write(to: scratch)
            for (url, id) in [(incoming, entry.track.id), (scratch, track.id)] {
                let copy = AudioPublication(meeting: entry.meeting.id, target: id, original: nil,
                                            identity: try IncomingAudio.Identity(url))
                try library.write(copy, to: library.publicationURL(id))
            }
            let unrelated = [UUID().uuidString + ".aac", "orphan-\(UUID()).aac", ".recovery-unknown.aac"]
            for name in unrelated { try packet.write(to: library.folder.appendingPathComponent(name)) }
            #expect(try library.reconcilePublications(in: library.load()))
            let remaining = try fm.contentsOfDirectory(atPath: library.folder.path)
            #expect(Set(remaining) == Set(unrelated + ["index.json"]))
        }
    }

    @Test func neverDeleteAnUnknownFileOrTheOnlySurvivingRepair() throws {
        try fixture { library, entry, track in
            let file = library.url(track)
            let marker = library.publicationURL(track.id)
            try packet.write(to: file)
            let copy = AudioPublication(meeting: entry.meeting.id, target: track.id, original: entry.track.id,
                                        identity: try IncomingAudio.Identity(file))
            try library.write(copy, to: marker)
            #expect(try !library.reconcilePublications(in: library.load()))
            #expect(try Data(contentsOf: file) == packet)
            try packet.write(to: library.url(entry.track))
            let replacement = Data([1, 2, 3, 4, 5, 6, 7, 8])
            try replacement.write(to: file, options: .atomic)
            #expect(try !library.reconcilePublications(in: library.load()))
            #expect(try Data(contentsOf: file) == replacement)
            try packet.write(to: marker)
            #expect(try !library.reconcilePublications(in: library.load()))
            #expect(try Data(contentsOf: file) == replacement)
        }
    }

    @Test func aMissingIndexOrActiveJournalCannotAuthorizeRollback() throws {
        try fixture { library, entry, _ in
            let file = library.url(entry.track)
            let marker = library.publicationURL(entry.track.id)
            try packet.write(to: file)
            let copy = AudioPublication(meeting: entry.meeting.id, target: entry.track.id, original: nil,
                                        identity: try IncomingAudio.Identity(file))
            try library.write(copy, to: marker)
            try fm.removeItem(at: library.indexURL)
            #expect(try !library.reconcilePublications(in: library.load()))
            #expect(fm.fileExists(atPath: marker.path))
            #expect(try Data(contentsOf: file) == packet)
            try library.write(LibraryIndex(), to: library.indexURL)
            try library.write(entry, to: library.activeURL)
            #expect(try library.reconcilePublications(in: library.load()))
            #expect(try Data(contentsOf: file) == packet)
            #expect(try library.readJournal()?.track.id == entry.track.id)
        }
    }

    @Test func unreadableClaimLeavesVerifiedAudioAndRollbackMarkerIntact() throws {
        try fixture { library, entry, _ in
            let file = library.url(entry.track)
            let claim = library.recoveryURL(entry.track.id)
            let marker = library.publicationURL(entry.track.id)
            try packet.write(to: file)
            let copy = AudioPublication(meeting: entry.meeting.id, target: entry.track.id, original: nil,
                                        identity: try IncomingAudio.Identity(file))
            try library.write(copy, to: marker)
            try fm.createSymbolicLink(at: claim, withDestinationURL: claim.appendingPathExtension("missing"))
            #expect(!fm.fileExists(atPath: claim.path))
            #expect(try !library.reconcilePublications(in: library.load()))
            #expect(fm.fileExists(atPath: marker.path))
            #expect(try Data(contentsOf: file) == packet)
            try fm.removeItem(at: claim)
            try library.write(entry, to: claim)
            #expect(try library.reconcilePublications(in: library.load()))
            #expect(!fm.fileExists(atPath: marker.path))
            #expect(try Data(contentsOf: file) == packet)
        }
    }

    @Test func publishingCannotOverwriteAnInaccessibleIndex() throws {
        try fixture { library, entry, track in
            let source = library.folder.appendingPathComponent("incoming")
            let target = library.url(track)
            try packet.write(to: source)
            let copy = AudioPublication(meeting: entry.meeting.id, target: track.id, original: nil,
                                        identity: try IncomingAudio.Identity(source))
            try fm.removeItem(at: library.indexURL)
            let missing = library.indexURL.appendingPathExtension("missing")
            try fm.createSymbolicLink(at: library.indexURL, withDestinationURL: missing)
            #expect(throws: CocoaError.self) {
                try library.publish(copy, index: LibraryIndex()) {
                    try fm.moveItem(at: source, to: target)
                } commit: { true }
            }
            #expect(try fm.destinationOfSymbolicLink(atPath: library.indexURL.path) == missing.path)
            #expect(try Data(contentsOf: source) == packet)
            #expect(!fm.fileExists(atPath: target.path))
        }
    }

    @Test func interruptedFlagSurvivesMergeAndDiscardCannotResumeRecovery() throws {
        try fixture { _, entry, track in
            var discarded = LibraryIndex()
            discarded.enqueueRemoval(entry.track)
            #expect(!discarded.needsRecovery(entry))
            var index = LibraryIndex()
            var meeting = entry.meeting
            index.insert(entry.track, in: meeting)
            meeting.interrupted = true
            index.insert(track, in: meeting)
            index.insert(entry.track, in: entry.meeting)
            #expect(index.meetings.first?.interrupted == true)
            index.retireAudio(for: meeting.id)
            #expect(index.meetings.first?.interrupted == true)
        }
    }
}
