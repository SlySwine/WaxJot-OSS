import Foundation

/// Structural checks for WaxJot's AAC-LC ADTS output. This counts complete
/// packets, not speech or signal quality. A decoder must still check the audio.
enum AudioIntegrity {
    enum Issue: String, Sendable {
        case empty, partialHeader, partialFrame, invalidHeader, unsupportedFormat, formatChanged
    }

    enum Failure: LocalizedError {
        case noFrames, damaged, changed, invalidDestination, unreadable

        var errorDescription: String? {
            switch self {
            case .noFrames: return "No complete AAC frames were found. The original is unchanged."
            case .damaged: return "Damage may hide later audio. Keep the original if you still need this recording."
            case .changed: return "The recording changed while it was being checked."
            case .invalidDestination: return "Recovery needs a new, unused file."
            case .unreadable: return "The recovered audio couldn’t be decoded. The original is unchanged."
            }
        }
    }

    struct Report: Equatable, Sendable {
        let byteCount: Int64
        fileprivate(set) var validBytes: Int64 = 0
        fileprivate(set) var frameCount: Int64 = 0
        fileprivate(set) var sampleFrames: Int64 = 0
        fileprivate(set) var sampleRate: Int = 0
        fileprivate(set) var channels: Int = 0
        fileprivate(set) var issue: Issue?
        fileprivate var partialSamples: Int64 = 0

        var trailingBytes: Int64 { byteCount - validBytes }
        var isComplete: Bool { issue == nil && frameCount > 0 && trailingBytes == 0 }
        var hasPartialTail: Bool { frameCount > 0 && (issue == .partialHeader || issue == .partialFrame) }
        /// AAC packet time includes encoder priming and padding.
        var duration: TimeInterval { sampleRate > 0 ? Double(sampleFrames) / Double(sampleRate) : 0 }
        var durationIncludingTail: TimeInterval {
            sampleRate > 0 ? Double(sampleFrames + partialSamples) / Double(sampleRate) : 0
        }
    }

    private static let rates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000,
                                24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350]
    private static let chunkSize = 128 * 1024

    /// Run this on a worker for large files. Stops at the first damaged packet.
    static func inspect(_ url: URL) throws -> Report {
        try scan(url, copyingTo: nil)
    }

    /// A Watch recorder stopped immediately after arming can flush up to
    /// 12 silent ADTS packets. Accept only the two exact 32 kHz mono packets
    /// verified to decode to zeros. Size or duration alone is insufficient.
    static func isWatchStandbyPadding(at url: URL, report: Report) -> Bool {
        let length = 11
        guard report.isComplete, (4...12).contains(report.frameCount),
              report.byteCount == report.frameCount * Int64(length),
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: Int(report.byteCount) + 1),
              data.count == report.byteCount else { return false }
        let header: [UInt8] = [0xff, 0xf9, 0x54, 0x60, 0x01, 0x60, 0x00, 0x00]
        for i in stride(from: 0, to: data.count, by: length) {
            guard data[i..<(i + 8)].elementsEqual(header),
                  data[i + 8] == 0xcc || data[i + 8] == 0xd0,
                  data[i + 9] == 0, data[i + 10] == 7 else { return false }
        }
        return true
    }

    /// Only the final incomplete packet may be left out. A receipt for a
    /// shorter prefix could otherwise erase later audio on the Watch.
    @discardableResult
    static func copyCompletePrefix(from source: URL, to destination: URL) throws -> Report {
        try publishCopy(from: source, to: destination) { _, _ in }
    }

    /// Validate the staged copy before exposing it at the final destination.
    static func publishCopy(from source: URL, to destination: URL,
                            validate: (URL, Report) throws -> Void) throws -> Report {
        let fm = FileManager.default
        guard source.isFileURL, destination.isFileURL,
              source.standardizedFileURL != destination.standardizedFileURL,
              !fm.fileExists(atPath: destination.path) else { throw Failure.invalidDestination }
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".recovery-\(UUID()).aac")
        #if os(iOS) || os(watchOS)
        try Data().write(to: temp, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data().write(to: temp, options: .withoutOverwriting)
        #endif
        defer { try? fm.removeItem(at: temp) }
        let report = try writePrefix(source, to: temp)
        guard report.frameCount > 0 else { throw Failure.noFrames }
        guard report.isComplete || report.hasPartialTail else { throw Failure.damaged }
        try Task.checkCancellation()
        try validate(temp, report)
        try Task.checkCancellation()
        // FileManager's move rejects a destination created during the scan.
        try fm.moveItem(at: temp, to: destination)
        return report
    }

    private static func writePrefix(_ source: URL, to temp: URL) throws -> Report {
        let output = try FileHandle(forWritingTo: temp)
        do {
            let report = try scan(source, copyingTo: output)
            try output.synchronize()
            try output.close()
            return report
        } catch {
            try? output.close()
            throw error
        }
    }

    private static func scan(_ url: URL, copyingTo output: FileHandle?) throws -> Report {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        guard length <= UInt64(Int64.max) else { throw Failure.changed }
        try input.seek(toOffset: 0)
        var report = Report(byteCount: Int64(length))
        var carry = Data()
        var remaining = length
        var version: UInt8?
        while remaining > 0 && report.issue == nil {
            try Task.checkCancellation()
            let count = Int(min(UInt64(chunkSize), remaining))
            try autoreleasepool {
                guard let next = try input.read(upToCount: count), !next.isEmpty else { throw Failure.changed }
                remaining -= UInt64(next.count)
                carry.append(next)
                let consumed = carry.withUnsafeBytes { bytes in
                    consume(bytes, report: &report, version: &version)
                }
                if let output, consumed > 0 { try output.write(contentsOf: carry.prefix(consumed)) }
                // ADTS uses a 13-bit frame length. At most 8,190 bytes cross a read boundary.
                carry = report.issue == nil ? Data(carry.dropFirst(consumed)) : Data()
            }
        }
        guard try input.seekToEnd() == length else { throw Failure.changed }
        if length == 0 {
            report.issue = .empty
        } else if report.issue == nil && !carry.isEmpty {
            if carry.count < 7 {
                report.issue = plausibleHeader(carry, after: report, version: version) ? .partialHeader : .invalidHeader
                // Without the last header byte the block count is unknown.
                if report.issue == .partialHeader { report.partialSamples = 4 * 1024 }
            } else {
                report.issue = containsLaterPacket(carry) ? .invalidHeader : .partialFrame
                if report.issue == .partialFrame { report.partialSamples = Int64(1 + (carry[6] & 3)) * 1024 }
            }
        }
        return report
    }

    /// Only a prefix consistent with the stream can be a torn header.
    private static func plausibleHeader(_ tail: Data, after report: Report, version: UInt8?) -> Bool {
        guard let version else { return true } // No complete packet, never recoverable.
        guard tail[0] == 0xff else { return false }
        if tail.count >= 2, tail[1] & 0xfe != 0xf0 | version { return false }
        if tail.count >= 3 {
            let rate = Int(tail[2] >> 2 & 15)
            guard tail[2] >> 6 == 1, tail[2] & 1 == 0, rate < rates.count,
                  rates[rate] == report.sampleRate else { return false }
        }
        if tail.count >= 4, Int(tail[3] >> 6) != report.channels { return false }
        if tail.count >= 5 {
            let lowBits = tail.count == 6 ? Int(tail[5] >> 5) : 7
            let maxSize = Int(tail[3] & 3) << 11 | Int(tail[4]) << 3 | lowBits
            guard maxSize >= (tail[1] & 1 == 1 ? 8 : 10) else { return false }
        }
        return true
    }

    /// A damaged frame length can masquerade as an interrupted final write.
    /// Examine only the remaining 8,190 bytes at most. A plausible packet
    /// vetoes trimming. Never resynchronize or append audio across a gap.
    private static func containsLaterPacket(_ tail: Data) -> Bool {
        tail.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for offset in 1..<bytes.count where bytes[offset] == 0xff {
                let suffix = UnsafeRawBufferPointer(rebasing: bytes[offset...])
                var candidate = Report(byteCount: Int64(suffix.count))
                var version: UInt8?
                if consume(suffix, report: &candidate, version: &version) > 0 { return true }
            }
            return false
        }
    }

    /// The ADTS fixed and variable headers occupy seven bytes before any CRC.
    /// Only AAC-LC with an explicit mono or stereo channel configuration is supported.
    private static func consume(_ bytes: UnsafeRawBufferPointer, report: inout Report,
                                version: inout UInt8?) -> Int {
        var offset = 0
        while bytes.count - offset >= 7 {
            let flags = bytes[offset + 1]
            guard bytes[offset] == 0xff, flags & 0xf6 == 0xf0 else {
                report.issue = .invalidHeader
                break
            }
            let profile = bytes[offset + 2]
            let rateIndex = Int(profile >> 2 & 15)
            let channels = Int(profile & 1) << 2 | Int(bytes[offset + 3] >> 6)
            guard profile >> 6 == 1, rateIndex < rates.count, (1...2).contains(channels) else {
                report.issue = .unsupportedFormat
                break
            }
            let rate = rates[rateIndex]
            let mpeg = flags & 8
            if let version, version != mpeg || report.sampleRate != rate || report.channels != channels {
                report.issue = .formatChanged
                break
            }
            let size = Int(bytes[offset + 3] & 3) << 11 | Int(bytes[offset + 4]) << 3 |
                       Int(bytes[offset + 5] >> 5)
            let blocks = Int(bytes[offset + 6] & 3) + 1
            // CRC-protected multi-block packets include block positions and per-block CRCs.
            let overhead = flags & 1 == 1 ? 7 : (blocks == 1 ? 9 : 7 + 4 * blocks)
            guard size >= overhead + blocks else {
                report.issue = .invalidHeader
                break
            }
            guard size <= bytes.count - offset else { break }
            version = mpeg
            report.channels = channels
            report.sampleRate = rate
            report.frameCount += 1
            report.sampleFrames += Int64(1024 * blocks)
            report.validBytes += Int64(size)
            offset += size
        }
        return offset
    }
}
