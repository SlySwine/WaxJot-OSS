import Foundation
import Testing
@testable import WaxJotCore

@Suite("Replacing an incomplete transfer")
struct IncomingAudioTests {
    private let packet = Data([0xff, 0xf1, 0x54, 0x40, 0x01, 0x1f, 0xfc, 0x00])

    private func fixture(_ body: (URL, URL, Data) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let temp = folder.appendingPathComponent("received")
        let dest = folder.appendingPathComponent("stored.aac")
        var bytes = Data()
        for _ in 0..<35_000 { bytes.append(packet) }
        try bytes.write(to: temp)
        try body(temp, dest, bytes)
    }

    @Test func missingOrExactCopy() throws {
        try fixture { temp, dest, bytes in
            let first = try IncomingAudio.prepare(temp, to: dest)
            #expect(first.duration == 1120)
            try first.install()
            #expect(try Data(contentsOf: dest) == bytes)
            try bytes.write(to: temp)
            let again = try IncomingAudio.prepare(temp, to: dest)
            #expect(again.isDuplicate)
            try again.install()
            #expect(try Data(contentsOf: dest) == bytes)
        }
    }

    @Test func truncatedButPlayablePrefixIsRepaired() throws {
        try fixture { temp, dest, bytes in
            try bytes.dropLast(8).write(to: dest)
            let verified = try IncomingAudio.prepare(temp, to: dest)
            #expect(!verified.isDuplicate)
            try verified.install()
            #expect(try Data(contentsOf: dest) == bytes)
        }
    }

    @Test func mismatchedPayloadAndTruncatedIncomingAreNotAccepted() throws {
        try fixture { temp, dest, bytes in
            var other = bytes
            other[bytes.count-1] = 7
            try other.write(to: dest)
            #expect(throws: (any Error).self) { try IncomingAudio.prepare(temp, to: dest) }
            #expect(try Data(contentsOf: dest) == other)
            try bytes.dropLast(1).write(to: temp)
            #expect(throws: (any Error).self) { try IncomingAudio.prepare(temp, to: dest) }
        }
    }

    @Test func oneTornPacketDoesNotExcuseOtherMissingPackets() throws {
        try fixture { temp, dest, bytes in
            // Each packet contains one 1,024-sample block at 32 kHz (32 ms).
            // Two whole packets and the last byte of a third went missing.
            let shortened = bytes.dropLast(2 * packet.count + 1)
            try shortened.write(to: temp)
            #expect(throws: AudioIntegrity.Failure.damaged) {
                try IncomingAudio.prepareInbox(temp, to: dest, duration: 1120) { _ in }
            }
            #expect(try Data(contentsOf: temp).count == shortened.count)
            #expect(!FileManager.default.fileExists(atPath: dest.path))
        }
    }

    @Test func inboxRepairNeverTrimsALinkedOrReplacedFile() throws {
        try fixture { temp, dest, bytes in
            let torn = bytes.dropLast()
            try torn.write(to: temp)
            try FileManager.default.linkItem(at: temp, to: dest)
            #expect(throws: AudioIntegrity.Failure.changed) {
                try IncomingAudio.prepareInbox(temp, to: dest, duration: 1120) { _ in }
            }
            #expect(try Data(contentsOf: dest) == torn)
            #expect(throws: AudioIntegrity.Failure.changed) {
                try IncomingAudio.prepareInbox(temp, to: dest, duration: 1120) { url in
                    try torn.write(to: url, options: .atomic)
                }
            }
            #expect(try Data(contentsOf: temp) == torn)
            #expect(try Data(contentsOf: dest) == torn)
        }
    }

    @Test func noReplacementAfterComparisonRace() throws {
        try fixture { temp, dest, bytes in
            try bytes.prefix(16).write(to: dest)
            let verified = try IncomingAudio.prepare(temp, to: dest)
            let replacement = Data([5, 6, 7])
            try replacement.write(to: dest, options: .atomic)
            #expect(throws: (any Error).self) { try verified.install() }
            #expect(try Data(contentsOf: dest) == replacement)
        }
    }

    @Test func changedSourceAfterVerificationNeverGetsCommitted() throws {
        try fixture { temp, dest, _ in
            let verified = try IncomingAudio.prepare(temp, to: dest)
            try Data().write(to: temp, options: .atomic)
            #expect(throws: (any Error).self) { try verified.install() }
            #expect(!FileManager.default.fileExists(atPath: dest.path))
        }
    }
}
