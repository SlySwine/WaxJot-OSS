import Foundation
import Testing
@testable import WaxJotCore

@Suite("AAC packet integrity")
struct AudioIntegrityTests {
    // Header-level fixtures deliberately use opaque data. The recovery
    // benchmark exercises real AAC payloads and decoder behavior.
    private func packet(_ bytes: Int = 51, rateIndex: Int = 5, channels: Int = 1,
                        blocks: Int = 1, crc: Bool = false) -> Data {
        precondition((7...8191).contains(bytes))
        var data = Data([
            0xff, crc ? 0xf0 : 0xf1, UInt8(0x40 | rateIndex << 2 | channels >> 2),
            UInt8((channels & 3) << 6 | bytes >> 11), UInt8(bytes >> 3 & 255),
            UInt8((bytes & 7) << 5 | 31), UInt8(0xfc | (blocks - 1))
        ])
        data.append(Data(repeating: 0xa5, count: bytes - 7))
        return data
    }

    private func files(_ body: (URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("AudioIntegrity-\(UUID())")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try body(folder.appendingPathComponent("original.aac"), folder.appendingPathComponent("copy.aac"))
    }

    @Test func standbyOnlyFiltersEarlyEncoderFlushes() throws {
        try files { source, _ in
            let now = Date()
            let start = now.addingTimeInterval(550)
            let created = now.addingTimeInterval(-30)
            var journal = CaptureJournal(meeting: Meeting(title: "Timed", started: start),
                track: RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0, fileName: "test.aac"))
            let priming = packet(17) + packet(17) + packet(17)
            try priming.write(to: source)
            func matches(_ date: Date) -> Bool {
                journal.isEarlyStandbyFlush(at: source, bytes: Int64(priming.count), now: date)
            }
            #expect(!matches(now)) // Manual and legacy journals never qualify.
            journal.standbyCreatedAt = created
            let restored = try JSONDecoder().decode(CaptureJournal.self, from: JSONEncoder().encode(journal))
            #expect(restored.isEarlyStandbyFlush(at: source, bytes: Int64(priming.count), now: now))
            #expect(!matches(created.addingTimeInterval(-1)))
            #expect(!matches(start.addingTimeInterval(-1)))
            #expect(!matches(start))
            #expect(!matches(start.addingTimeInterval(1)))
            try FileManager.default.setAttributes([.modificationDate: start], ofItemAtPath: source.path)
            #expect(!matches(now))
            for data in [priming + packet(), packet(51, rateIndex: 4), packet(51, channels: 2),
                         priming + Data([0xff]), packet(51, blocks: 4)] {
                try data.write(to: source)
                #expect(!journal.isEarlyStandbyFlush(at: source, bytes: Int64(data.count), now: now))
            }
        }
    }

    @Test func watchHandoffOnlyIgnoresVerifiedSilentPaddingWellBeforeStart() throws {
        try files { (source, _) throws in
            let now = Date()
            let start = now.addingTimeInterval(45 * 60)
            var journal = CaptureJournal(meeting: Meeting(title: "Fourth", started: start),
                track: RecordingTrack(id: UUID(), mic: .watch, started: start, duration: 0, fileName: "test.aac"),
                standbyCreatedAt: now.addingTimeInterval(-1))
            // Two variants of the 32 kHz mono silence packet. Both decode to zeros.
            let silent = Data([0xff, 0xf9, 0x54, 0x60, 0x01, 0x60, 0, 0, 0xd0, 0, 7])
            var alternate = silent
            alternate[8] = 0xcc
            var padding = Data()
            for _ in 0..<6 { padding += silent + alternate }
            func matches(_ data: Data, at date: Date) throws -> Bool {
                try data.write(to: source)
                return journal.isEarlyStandbyFlush(at: source, bytes: Int64(data.count), now: date)
            }
            #expect(try matches(padding, at: now))
            #expect(try matches(padding.prefix(44), at: now))
            #expect(try !matches(padding + silent, at: now))
            var unknown = padding
            unknown[8] ^= 1
            #expect(try !matches(unknown, at: now))
            #expect(try !matches(padding.dropLast(), at: now))
            #expect(try !matches(padding, at: start.addingTimeInterval(-1)))
            #expect(try !matches(padding, at: start))
            let watch = journal.track
            journal.track = RecordingTrack(id: UUID(), mic: .phone, started: start, duration: 0, fileName: "test.aac")
            #expect(try !matches(padding, at: now))
            journal.track = watch
            journal.standbyCreatedAt = nil
            #expect(try !matches(padding, at: now))
        }
    }

    @Test func variablePacketSizesAndRawBlocks() throws {
        try files { source, _ in
            let bytes = packet(17) + packet(100, blocks: 2, crc: true) + packet(300, crc: true)
            try bytes.write(to: source)
            let report = try AudioIntegrity.inspect(source)
            #expect(report.isComplete)
            #expect(report.frameCount == 3)
            #expect(report.sampleFrames == 4096)
            #expect(report.validBytes == Int64(bytes.count))
            #expect(report.sampleRate == 32_000 && report.channels == 1)
            #expect(report.duration == 0.128)
        }
    }

    @Test func everyPossibleCutInLastPacketPreservesExactPrefix() throws {
        try files { source, copy in
            let prefix = packet(13) + packet(46)
            let last = packet(23)
            for length in 1..<last.count {
                let bytes = prefix + last.prefix(length)
                try bytes.write(to: source)
                let output = copy.appendingPathExtension(String(length))
                let report = try AudioIntegrity.copyCompletePrefix(from: source, to: output)
                #expect(!report.isComplete)
                #expect(report.issue == (length < 7 ? .partialHeader : .partialFrame))
                #expect(report.frameCount == 2 && report.trailingBytes == Int64(length))
                #expect(try Data(contentsOf: source) == bytes)
                #expect(try Data(contentsOf: output) == prefix)
                #expect(try AudioIntegrity.inspect(output).isComplete)
            }
        }
    }

    @Test func neverScansPastCorruptOrDifferentFormatPackets() throws {
        try files { source, _ in
            var badLayer = packet()
            badLayer[1] |= 2
            var badProfile = packet()
            badProfile[2] |= 0x80
            var differentVersion = packet()
            differentVersion[1] |= 8
            let cases: [(Data, AudioIntegrity.Issue)] = [
                (badLayer, .invalidHeader), (packet(7), .invalidHeader),
                (packet(9, crc: true), .invalidHeader), (badProfile, .unsupportedFormat),
                (packet(rateIndex: 15), .unsupportedFormat), (packet(channels: 0), .unsupportedFormat),
                (packet(rateIndex: 4), .formatChanged), (packet(channels: 2), .formatChanged),
                (differentVersion, .formatChanged), (Data(repeating: 0, count: 7), .invalidHeader)
            ]
            for (damaged, expected) in cases {
                let bytes = packet(29) + damaged + packet(43)
                try bytes.write(to: source)
                let report = try AudioIntegrity.inspect(source)
                #expect(report.issue == expected)
                #expect(report.frameCount == 1)
                #expect(report.validBytes == 29)
                #expect(report.trailingBytes == Int64(bytes.count) - 29)
            }
        }
    }

    @Test func recoveryNeverPublishesAPrefixThatWouldDiscardLaterPackets() throws {
        try files { source, copy in
            var broken = packet()
            broken[0] = 0
            let later = packet(78) + packet(61)
            for damaged in [broken, packet(rateIndex: 4), packet(channels: 0)] {
                let bytes = packet(29) + damaged + later
                try bytes.write(to: source)
                #expect(throws: (any Error).self) {
                    try AudioIntegrity.copyCompletePrefix(from: source, to: copy)
                }
                #expect(try Data(contentsOf: source) == bytes)
                let files = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
                #expect(files == ["original.aac"])
            }
        }
    }

    @Test func damagedFrameLengthCannotDisguiseLaterAudioAsATruncatedTail() throws {
        try files { source, copy in
            // A corrupted 13-bit size claims the rest of the file and more.
            let bytes = packet(29) + packet(8191).prefix(60) + packet(71) + packet(89)
            try bytes.write(to: source)
            #expect(throws: AudioIntegrity.Failure.damaged) {
                try AudioIntegrity.copyCompletePrefix(from: source, to: copy)
            }
            #expect(try Data(contentsOf: source) == bytes)
            #expect(!FileManager.default.fileExists(atPath: copy.path))
        }
    }

    @Test func shortJunkIsNotARecoverableHeader() throws {
        try files { source, _ in
            let impossible = [Data([0]), Data([0xff, 0x00]), Data([0xff, 0xf9]),
                              packet(rateIndex: 4).prefix(3), packet(channels: 2).prefix(4),
                              packet(7).prefix(5), packet(7).prefix(6)]
            for tail in impossible {
                try (packet() + tail).write(to: source)
                #expect(try !AudioIntegrity.inspect(source).hasPartialTail)
            }
        }
    }

    @Test func handlesHeadersAndMaximumPacketsAcrossReadBoundaries() throws {
        try files { source, copy in
            let large = packet(8191)
            var bytes = Data()
            // One byte of the next header fits in the first 128 KiB read.
            for _ in 0..<16 { bytes.append(large) }
            bytes.append(packet(15))
            #expect(bytes.count == 131_071)
            for _ in 0..<18 { bytes.append(large) }
            try bytes.write(to: source)
            let result = try AudioIntegrity.copyCompletePrefix(from: source, to: copy)
            #expect(result.isComplete && result.frameCount == 35)
            #expect(try Data(contentsOf: copy) == bytes)
        }
    }

    @Test func zeroFramesNeverCreateARecoveryFile() throws {
        try files { source, copy in
            for bytes in [Data(), Data([0xff, 0xf9]), Data(packet(78).dropLast(1)), Data(repeating: 1, count: 19)] {
                try bytes.write(to: source)
                let report = try AudioIntegrity.inspect(source)
                #expect(!report.isComplete && report.duration == 0 && report.validBytes == 0)
                #expect(throws: AudioIntegrity.Failure.noFrames) {
                    try AudioIntegrity.copyCompletePrefix(from: source, to: copy)
                }
                #expect(!FileManager.default.fileExists(atPath: copy.path))
                #expect(try Data(contentsOf: source) == bytes)
            }
        }
    }

    @Test func failedValidationAndDestinationRacesNeverReplaceData() throws {
        try files { source, target in
            let bytes = packet(21)
            try bytes.write(to: source)
            #expect(throws: AudioIntegrity.Failure.invalidDestination) {
                try AudioIntegrity.copyCompletePrefix(from: source, to: source)
            }
            #expect(throws: AudioIntegrity.Failure.unreadable) {
                try AudioIntegrity.publishCopy(from: source, to: target) { _, _ in
                    throw AudioIntegrity.Failure.unreadable
                }
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
            let other = Data("another recording".utf8)
            #expect(throws: (any Error).self) {
                try AudioIntegrity.publishCopy(from: source, to: target) { _, _ in
                    try other.write(to: target)
                }
            }
            #expect(throws: AudioIntegrity.Failure.invalidDestination) {
                try AudioIntegrity.copyCompletePrefix(from: source, to: target)
            }
            #expect(try Data(contentsOf: target) == other)
            #expect(try Data(contentsOf: source) == bytes)
            let contents = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
            #expect(contents.sorted() == ["copy.aac", "original.aac"])
        }
    }

    @Test func multiHourDurationUsesWideSampleCounts() throws {
        try files { source, _ in
            // Twenty hours at 32 kHz exceeds a signed 32-bit PCM frame count.
            let frame = packet(19, blocks: 4)
            var kilopacket = Data()
            for _ in 0..<1_000 { kilopacket.append(frame) }
            try Data().write(to: source)
            let writer = try FileHandle(forWritingTo: source)
            for _ in 0..<562 { try writer.write(contentsOf: kilopacket) }
            try writer.write(contentsOf: kilopacket.prefix(500 * frame.count))
            try writer.close()
            let report = try AudioIntegrity.inspect(source)
            #expect(report.isComplete && report.frameCount == 562_500)
            #expect(report.sampleFrames == 2_304_000_000)
            #expect(report.duration == 72_000)
        }
    }
}
