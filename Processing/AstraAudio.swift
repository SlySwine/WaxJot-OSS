import Accelerate
import AVFAudio
import Darwin
import Foundation

/// A sparse, immutable index over WaxJot's 32 kHz mono AAC-LC recordings.
/// A retry can seek straight to one segment. No audio stays in the index and
/// no intermediate audio is written to disk.
struct AstraAudio: Sendable {
    struct Segment: Sendable {
        let index: Int
        let start: TimeInterval
        let end: TimeInterval
        let duration: TimeInterval
        let data: Data
        let mimeType = "audio/mp4"
        var fileName: String { String(format: "segment-%05d.m4a", index + 1) }
    }

    enum Failure: LocalizedError {
        case changed, unreadable, unsupported, oversized, invalidSegment

        var errorDescription: String? {
            switch self {
            case .changed: "The recording changed or is no longer available. Start again from the meeting."
            case .unreadable: "This recording is empty or incomplete. Check recovery before trying again."
            case .unsupported: "Audio preparation requires WaxJot’s 32 kHz mono AAC format."
            case .oversized: "This audio segment is too large to prepare safely."
            case .invalidSegment: "The saved position no longer matches the recording."
            }
        }
    }

    private static let rate = 32_000
    private static let samplesPerPacket = 1_024
    private static let longPackets = 7_500 // Exactly 240 seconds.
    private static let shortPackets = 1_875 // Exactly 60 seconds.
    private static let tailPackets = 469 // Move ~15 s instead of sending padding alone.
    private static let maxBytes = 8 * 1_024 * 1_024

    private struct Boundary: Sendable {
        let packet: Int64
        let byte: Int64
        let previous: Int64
    }

    private let url: URL
    private let identity: Identity
    private let boundaries: [Boundary] // Includes one past the final packet.

    var count: Int { boundaries.count - 1 }
    var duration: TimeInterval { start(at: count) }

    /// The terminal index is also a valid progress checkpoint.
    func start(at index: Int) -> TimeInterval {
        Self.seconds(boundaries[min(count, max(0, index))].packet)
    }

    private static func seconds(_ packets: Int64) -> TimeInterval {
        Double(packets) * Double(samplesPerPacket) / Double(rate)
    }

    /// Validate the entire frame sequence before any segment becomes available.
    /// One pass, keeping only byte and packet positions at segment boundaries.
    @concurrent static func open(url: URL, shortSections: Bool = false) async throws -> Self {
        try withFile(url) { file, identity in
            guard identity.length > 0 else { throw Failure.unreadable }
            var points: [Boundary] = []
            var shift: Boundary?
            var packet: Int64 = 0
            var previous: Int64 = 0
            let stride = Int64(shortSections ? shortPackets : longPackets)
            var nearby: [Boundary] = []
            var pauses: PauseFinder?
            defer { pauses?.file.close() }
            try walk(file, bytes: 0..<identity.length) { byte, _ in
                let offset = packet % stride
                if offset == 0 {
                    points.append(Boundary(packet: packet, byte: byte, previous: previous))
                } else if offset == stride - Int64(tailPackets) {
                    shift = Boundary(packet: packet, byte: byte, previous: previous)
                }
                // Minute marks stay anchored to the original clock, so quiet
                // cuts never accumulate drift or change the request count.
                if shortSections && packet >= stride - 64 && (offset >= stride - 64 || offset < 64) {
                    nearby.append(Boundary(packet: packet, byte: byte, previous: previous))
                    if nearby.count == 128 {
                        try Task.checkCancellation()
                        if points.count == 2 { pauses = PauseFinder(url) }
                        if let split = pauses?.split(from: nearby[0].packet) {
                            points[points.count - 1] = nearby[split]
                        }
                        nearby.removeAll(keepingCapacity: true)
                    }
                }
                previous = byte
                packet += 1
            }
            guard let last = points.last else { throw Failure.unreadable }
            if points.count > 1, packet - last.packet < Int64(tailPackets), let shift {
                points[points.count - 1] = shift
            }
            points.append(Boundary(packet: packet, byte: identity.length, previous: previous))
            for (a, b) in zip(points, points.dropFirst()) {
                guard b.byte - a.previous <= maxBytes else { throw Failure.oversized }
            }
            return Self(url: url, identity: identity, boundaries: points)
        }
    }

    /// Only short, coarsely timed sections use this optional measurement.
    /// Decode 4.096 seconds around each proposed cut. Leave the original
    /// boundary alone for continuous speech, failed seeks or unknown levels.
    private struct PauseFinder {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer

        init?(_ url: URL) {
            guard let file = try? AVAudioFile(forReading: url),
                  file.processingFormat.sampleRate == Double(rate),
                  file.processingFormat.channelCount == 1,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: UInt32(128 * samplesPerPacket)) else { return nil }
            self.file = file
            self.buffer = buffer
        }

        func split(from packet: Int64) -> Int? {
            let start = packet * Int64(samplesPerPacket)
            file.framePosition = start
            guard file.framePosition == start,
                  (try? file.read(into: buffer, frameCount: buffer.frameCapacity)) != nil,
                  buffer.frameLength == buffer.frameCapacity,
                  let signal = buffer.floatChannelData?.pointee else { return nil }
            var levels: [Int] = []
            levels.reserveCapacity(128)
            for i in 0..<128 {
                var rms: Float = 0
                vDSP_rmsqv(signal + i * samplesPerPacket, 1, &rms, vDSP_Length(samplesPerPacket))
                guard rms.isFinite else { return nil }
                levels.append(Int((min(1, rms) * 32_768).rounded()))
            }
            // Quantize first. Require 128 ms of quiet on *each* side, at
            // most ~-42 dBFS and well below the local 85th percentile.
            let threshold = min(246, max(8, levels.sorted()[108] / 6))
            var best: Int?
            var run = 0
            for (i, level) in levels.enumerated() {
                run = level <= threshold ? run + 1 : 0
                let candidate = i - 3
                if run >= 8 && abs(candidate - 64) < abs((best ?? -1) - 64) { best = candidate }
            }
            return best
        }
    }

    /// Every invocation owns its file descriptor and output buffer. No mutable
    /// cursor is shared across cancellation, concurrent retries or out-of-order reads.
    @concurrent func segment(at index: Int) async throws -> Segment {
        try Task.checkCancellation()
        guard index >= 0, index < count else { throw Failure.invalidSegment }
        let a = boundaries[index], b = boundaries[index + 1]
        let bytes = a.previous..<b.byte
        let packets = Int(b.packet - a.packet)
        let priming = index == 0 ? 0 : 1
        let data = try Self.withFile(url, expected: identity) { file, _ in
            var writer = M4A(packets: packets, priming: priming, capacity: Int(bytes.count))
            try Self.walk(file, bytes: bytes) { byte, payload in
                guard writer.written < packets + priming,
                      writer.written != priming || byte == a.byte else { throw Failure.changed }
                writer.append(payload)
            }
            guard writer.written == packets + priming else { throw Failure.changed }
            return writer.finish()
        }
        guard data.count <= Self.maxBytes else { throw Failure.oversized }
        try Task.checkCancellation()
        return Segment(index: index, start: start(at: index), end: start(at: index + 1),
                       duration: Self.seconds(b.packet - a.packet), data: data)
    }

    private struct Identity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t
        let length: Int64
        let modified: Int
        let nanoseconds: Int

        init(_ attributes: stat) throws {
            guard attributes.st_mode & S_IFMT == S_IFREG else { throw Failure.unreadable }
            device = attributes.st_dev
            inode = attributes.st_ino
            length = attributes.st_size
            modified = attributes.st_mtimespec.tv_sec
            nanoseconds = attributes.st_mtimespec.tv_nsec
        }
    }

    private static func withFile<T>(_ url: URL, expected: Identity? = nil,
                                    body: (FileHandle, Identity) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard url.isFileURL else { throw Failure.unreadable }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.changed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0 else { throw Failure.changed }
        let identity = try Identity(attributes)
        if let expected, identity != expected { throw Failure.changed }
        let result = try body(file, identity)
        try Task.checkCancellation()
        // Reject replacement, deletion or mutation during a read before returning any bytes.
        guard lstat(url.path, &attributes) == 0, try Identity(attributes) == identity else {
            throw Failure.changed
        }
        return result
    }

    /// Accept a single raw AAC-LC access unit per ADTS frame. Apple can use
    /// either MPEG-2 or MPEG-4 transport headers. Never scan past damage or
    /// include ADTS headers or optional CRC bytes in the MP4 payload.
    private static func walk(_ file: FileHandle, bytes: Range<Int64>,
                             packet: (Int64, UnsafeRawBufferPointer) throws -> Void) throws {
        try file.seek(toOffset: UInt64(bytes.lowerBound))
        var position = bytes.lowerBound
        var left = bytes.upperBound - position
        var carry = Data()
        var version: UInt8?
        while left > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let read = try file.read(upToCount: Int(min(left, 128 * 1_024))),
                      !read.isEmpty else { throw Failure.changed }
                left -= Int64(read.count)
                if carry.isEmpty { carry = read } else { carry.append(read) }
                let consumed = try carry.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> Int in
                    var i = 0
                    while raw.count - i >= 7 {
                        let flags = raw[i + 1], profile = raw[i + 2]
                        guard raw[i] == 0xff, flags & 0xf6 == 0xf0 else { throw Failure.unreadable }
                        guard profile >> 6 == 1, profile >> 2 & 15 == 5,
                              profile & 1 == 0, raw[i + 3] >> 6 == 1, raw[i + 6] & 3 == 0
                        else { throw Failure.unsupported }
                        if let version, version != flags & 8 { throw Failure.unsupported }
                        version = flags & 8
                        let header = flags & 1 == 0 ? 9 : 7
                        let size = Int(raw[i + 3] & 3) << 11 | Int(raw[i + 4]) << 3 | Int(raw[i + 5] >> 5)
                        guard size > header else { throw Failure.unreadable }
                        if size > raw.count - i { break }
                        let payload = UnsafeRawBufferPointer(rebasing: raw[(i + header)..<(i + size)])
                        try packet(position + Int64(i), payload)
                        i += size
                    }
                    return i
                }
                position += Int64(consumed)
                carry = Data(carry.dropFirst(consumed))
            }
        }
        guard carry.isEmpty, position == bytes.upperBound else { throw Failure.unreadable }
    }
}

/// One audio track, one MP4 chunk, variable-sized AAC samples. All sizes and
/// offsets are bounded by the enclosing segment. Keep the movie header first
/// so a decoder can read the bytes sequentially without a seekable file.
private struct M4A {
    private var output: Data
    private var sizes: [UInt32] = []
    private let sizeOffset: Int
    private let mediaOffset: Int
    var written: Int { sizes.count }

    init(packets: Int, priming: Int, capacity: Int) {
        let samples = UInt32(packets + priming)
        let playTime = UInt32(packets * 1_024)
        let rate: UInt32 = 32_000
        var table = 0
        var header = Data(capacity: capacity + Int(samples) * 4 + 1_024)
        header.box("ftyp") {
            $0.append(contentsOf: "M4A ".utf8)
            $0.words(0)
            $0.append(contentsOf: "M4A mp42isom".utf8)
        }
        header.box("moov") { movie in
            movie.box("mvhd") {
                $0.words(0, 0, 0, rate, playTime, 0x10000, 0x01000000, 0, 0)
                $0.identityMatrix()
                $0.words(0, 0, 0, 0, 0, 0, 2)
            }
            movie.box("trak") { track in
                track.box("tkhd") {
                    $0.words(7, 0, 0, 1, 0, playTime, 0, 0, 0, 0x01000000)
                    $0.identityMatrix()
                    $0.words(0, 0)
                }
                // AAC overlap-add needs the preceding packet at a boundary.
                // The edit and roll group decode it but exclude it from playback.
                track.box("edts") {
                    $0.box("elst") { $0.words(0, 1, playTime, UInt32(priming * 1_024), 0x10000) }
                }
                track.box("mdia") { media in
                    media.box("mdhd") { $0.words(0, 0, 0, rate, samples * 1_024, 0x55c40000) } // und
                    media.box("hdlr") {
                        $0.words(0, 0, 0x736f756e, 0, 0, 0) // soun
                        $0.append(0)
                    }
                    media.box("minf") { info in
                        info.box("smhd") { $0.words(0, 0) }
                        info.box("dinf") {
                            $0.box("dref") {
                                $0.words(0, 1)
                                $0.box("url ") { $0.words(1) }
                            }
                        }
                        info.box("stbl") { stbl in
                            Self.description(in: &stbl)
                            stbl.box("stts") { $0.words(0, 1, samples, 1_024) }
                            stbl.box("stsc") { $0.words(0, 1, 1, samples, 1) }
                            stbl.box("sgpd") {
                                $0.words(1 << 24, 0x726f6c6c, 2, 1) // roll
                                $0.append(contentsOf: [0xff, 0xff]) // roll_distance = -1
                            }
                            stbl.box("sbgp") { $0.words(0, 0x726f6c6c, 1, samples, 1) }
                            stbl.box("stsz") {
                                $0.words(0, 0, samples)
                                table = $0.count
                                $0.count += Int(samples) * 4
                            }
                            stbl.box("stco") { $0.words(0, 1, 0) }
                        }
                    }
                }
            }
        }
        // stco is the last field of moov. Point to the first raw AAC byte.
        header.patch(header.count - 4, UInt32(header.count + 8))
        mediaOffset = header.count
        header.words(0, 0x6d646174) // mdat
        sizeOffset = table
        sizes.reserveCapacity(Int(samples))
        output = header
    }

    mutating func append(_ packet: UnsafeRawBufferPointer) {
        sizes.append(UInt32(packet.count).bigEndian)
        output.append(contentsOf: packet)
    }

    mutating func finish() -> Data {
        sizes.withUnsafeBytes { output.replaceSubrange(sizeOffset..<(sizeOffset + $0.count), with: $0) }
        output.patch(mediaOffset, UInt32(output.count - mediaOffset))
        return output
    }

    private static func description(in table: inout Data) {
        table.box("stsd") {
            $0.words(0, 1)
            $0.box("mp4a") {
                $0.words(0, 1, 0, 0, 0x00010010, 0, 32_000 << 16)
                $0.box("esds") {
                    $0.words(0)
                    // MPEG-4 ES, decoder configuration, AAC-LC AudioSpecificConfig
                    // 0x1288 (32 kHz, one channel, 1024 samples), SL configuration.
                    $0.append(contentsOf: [3, 25, 0, 1, 0, 4, 17, 0x40, 0x15, 0, 24, 0])
                    $0.words(192_000, 64_000)
                    $0.append(contentsOf: [5, 2, 0x12, 0x88, 6, 1, 2])
                }
            }
        }
    }
}

private extension Data {
    mutating func box(_ name: String, _ contents: (inout Data) -> Void) {
        let start = count
        words(0)
        append(contentsOf: name.utf8)
        contents(&self)
        patch(start, UInt32(count - start))
    }

    mutating func patch(_ offset: Int, _ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) {
            replaceSubrange(offset..<(offset + 4), with: $0)
        }
    }

    mutating func words(_ values: UInt32...) {
        for value in values { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    }

    mutating func identityMatrix() {
        words(0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000)
    }
}
