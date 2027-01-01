import Accelerate
import AudioToolbox
import Foundation

/// ExtAudioFile decodes AAC/PCM and continuously resamples to mono. Keeping one
/// converter open avoids independent rounding errors on each 30-second window.
final class RecordingWindows {
    static let rate = 16_000
    private static let limit = 30 * rate
    private let file: ExtAudioFileRef
    private var buffer = [Float](repeating: 0, count: limit + 1)
    private var buffered = 0
    private var firstFrame = 0
    var nextFrame: Int { firstFrame }
    private var eof = false

    struct Window {
        let start: TimeInterval
        let samples: [Float]
        var end: TimeInterval { start + Double(samples.count) / Double(rate) }

        /// Whisper detects a single language per call. In mixed mode, recheck after clear
        /// pauses. Cap the number of calls so noisy recordings can't cause unbounded work.
        func decoderRanges(automatic: Bool) -> [Range<Int>] {
            guard let range = audible(in: samples.indices) else { return [] }
            guard automatic, range.count >= 7 * rate else { return [range] }
            let step = rate / 10
            var start = range.lowerBound
            var pause: Int?
            var parts: [Range<Int>] = []
            samples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                var rms: Float = 0
                vDSP_rmsqv(base + start, 1, &rms, vDSP_Length(range.count))
                let quiet = max(0.00001, min(0.002, rms * 0.05))
                for pos in stride(from: start, through: range.upperBound - step, by: step) {
                    var level: Float = 0
                    vDSP_rmsqv(base + pos, 1, &level, vDSP_Length(step))
                    if level < quiet {
                        pause = pause ?? pos
                    } else if let began = pause {
                        pause = nil
                        guard pos - began >= rate, began - start >= 3 * rate,
                              range.upperBound - pos >= 3 * rate else { continue }
                        let split = (began + pos) / 2
                        parts.append(start..<split)
                        start = split
                        if parts.count == 2 { break }
                    }
                }
            }
            guard !parts.isEmpty else { return [range] }
            parts.append(start..<range.upperBound)
            return parts.compactMap { audible(in: $0) }
        }

        /// Some models label the first words as starting at zero even after a long digital
        /// pause. Remove only the near-zero edges and keep 200 ms of context on both sides.
        private func audible(in range: Range<Int>) -> Range<Int>? {
            let block = samples[range]
            guard let first = block.firstIndex(where: { abs($0) > 0.00001 }),
                  let last = block.lastIndex(where: { abs($0) > 0.00001 }) else { return nil }
            return max(range.lowerBound, first - rate / 5)..<min(range.upperBound, last + 1 + rate / 5)
        }
    }

    init(url: URL) throws {
        var handle: ExtAudioFileRef?
        guard url.isFileURL, ExtAudioFileOpenURL(url as CFURL, &handle) == noErr,
              let handle else { throw WhisperFailure.audio }
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
            mBitsPerChannel: 32, mReserved: 0
        )
        let status = ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat,
                                             UInt32(MemoryLayout.size(ofValue: format)), &format)
        guard status == noErr else {
            ExtAudioFileDispose(handle)
            throw WhisperFailure.audio
        }
        file = handle
    }

    deinit { ExtAudioFileDispose(file) }

    func next() throws -> Window? {
        while !eof && buffered < buffer.count {
            var count = UInt32(buffer.count - buffered)
            let status = buffer.withUnsafeMutableBufferPointer { destination in
                let data = AudioBuffer(mNumberChannels: 1, mDataByteSize: count * 4,
                                       mData: destination.baseAddress?.advanced(by: buffered))
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: data)
                return ExtAudioFileRead(file, &count, &list)
            }
            guard status == noErr else { throw WhisperFailure.audio }
            buffered += Int(count)
            eof = count == 0
        }
        guard buffered > 0 else { return nil }

        // One sample of look-ahead distinguishes an exact final window from a boundary.
        let (length, overlap) = buffered <= Self.limit ? (buffered, 0) : Self.boundary(buffer)
        let result = Window(start: Double(firstFrame) / Double(Self.rate), samples: Array(buffer.prefix(length)))
        let advance = length - overlap
        firstFrame += advance
        buffered -= advance
        if buffered > 0 {
            buffer.withUnsafeMutableBytes { memory in
                if let base = memory.baseAddress {
                    memmove(base, base.advanced(by: advance * 4), buffered * 4)
                }
            }
        }
        return result
    }

    /// Cut in a 300 ms pause near the end. With continuous speech, keep one second
    /// of context across the cut and reconcile repeated words after decoding.
    static func boundary(_ samples: [Float]) -> (length: Int, overlap: Int) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, samples.count >= limit else { return (samples.count, 0) }
            let width = rate * 3 / 10
            var level: Float = 0
            vDSP_rmsqv(base, 1, &level, vDSP_Length(limit))
            var threshold = max(0.00001, level * 0.15)
            var cut: Int?
            for start in stride(from: limit - width, through: limit - rate * 6, by: -rate / 10) {
                var volume: Float = 0
                vDSP_rmsqv(base + start, 1, &volume, vDSP_Length(width))
                if volume < threshold {
                    cut = start + width / 2
                    threshold = volume
                }
            }
            if let cut { return (cut, 0) }
            return (limit, rate)
        }
    }
}
