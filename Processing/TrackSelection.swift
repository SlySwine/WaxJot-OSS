import AVFAudio
import Foundation

/// Read-only comparison of the local mono ADTS sources for one meeting.
/// Never starts an audio session or sends any data to speech recognition.
enum TrackSelection {
    typealias Choice = TrackQuality.Choice
    typealias Source = (track: RecordingTrack, url: URL)

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? {
            "No recording could be read. Check the originals and try again."
        }
    }

    // Only one decoder and PCM buffer at a time, even if many older backups
    // need checking at launch. The actor runs off the recorder's main actor.
    private actor SignalReader {
        func read(_ url: URL) throws -> Bool {
            try Task.checkCancellation()
            let original = try IncomingAudio.Identity(url)
            let result = try containsSignal(url)
            guard try IncomingAudio.Identity(url) == original else { throw AudioIntegrity.Failure.changed }
            try Task.checkCancellation()
            return result
        }
    }
    private static let signalReader = SignalReader()

    /// A muted input can yield a perfectly playable AAC with a normal
    /// duration. This checks decoded samples, never speech or loudness.
    static func hasSignal(_ url: URL) async throws -> Bool {
        try await signalReader.read(url)
    }

    private static func containsSignal(_ url: URL) throws -> Bool {
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        defer { file.close() }
        let format = file.processingFormat
        guard format.channelCount == 1,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else { throw Failure.unreadable }
        func read(_ count: AVAudioFrameCount) throws -> Bool {
            try Task.checkCancellation()
            try file.read(into: pcm, frameCount: count)
            guard pcm.frameLength > 0, let samples = pcm.floatChannelData?.pointee else { throw Failure.unreadable }
            for i in 0..<Int(pcm.frameLength) where samples[i] != 0 {
                guard samples[i].isFinite else { throw Failure.unreadable }
                return true
            }
            return false
        }
        if try read(pcm.frameCapacity) { return true }
        // Never trust an estimated ADTS duration as EOF. Only count the
        // packets for a silent opening, then check every remaining sample.
        let report = try AudioIntegrity.inspect(url)
        guard report.isComplete, report.channels == 1, Double(report.sampleRate) == format.sampleRate
        else { throw Failure.unreadable }
        var decoded = Int64(pcm.frameLength)
        while decoded < report.sampleFrames {
            let count = min(Int64(pcm.frameCapacity), report.sampleFrames - decoded)
            if try read(AVAudioFrameCount(count)) { return true }
            decoded += Int64(pcm.frameLength)
        }
        guard decoded == report.sampleFrames else { throw Failure.unreadable }
        return false
    }

    static func recommend(_ sources: [Source]) async throws -> Choice {
        try Task.checkCancellation()
        let job = Task.detached(priority: .utility) { try compare(sources) }
        return try await withTaskCancellationHandler {
            let choice = try await job.value
            try Task.checkCancellation()
            return choice
        } onCancel: {
            job.cancel()
        }
    }

    private static func compare(_ sources: [Source]) throws -> Choice {
        var readings: [TrackQuality] = []
        var seen = Set<UUID>()
        for (track, url) in sources where url.isFileURL && seen.insert(track.id).inserted {
            try Task.checkCancellation()
            do {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? 0) > 0 else { continue }
                if sources.count == 1 {
                    // A single source needs only a decoder check, not a second
                    // pass over the whole file before transcription.
                    let file = try AVAudioFile(forReading: url)
                    defer { file.close() }
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_024)
                    else { throw Failure.unreadable }
                    try file.read(into: buffer)
                    guard buffer.frameLength > 0 else { throw Failure.unreadable }
                    return Choice(trackID: track.id, reason: "Recorded on \(track.mic.rawValue).")
                }
                readings.append(try measure(track, at: url))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // One missing or damaged source must not block its usable peer.
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        guard let choice = TrackQuality.choose(readings) else { throw Failure.unreadable }
        return choice
    }

    private static func measure(_ track: RecordingTrack, at url: URL) throws -> TrackQuality {
        // Count packets once. Bit-rate estimates can be inaccurate for quiet ADTS.
        let report = try AudioIntegrity.inspect(url)
        guard report.isComplete, report.channels == 1 else { throw Failure.unreadable }
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url)
        defer { file.close() }
        let rate = report.sampleRate
        let format = file.processingFormat
        guard format.sampleRate == Double(rate), format.channelCount == 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 2))
        else { throw Failure.unreadable }
        var meter = TrackQuality.Meter()
        var position: Int64 = 0
        for window in TrackQuality.windows(frames: report.sampleFrames, rate: rate) {
            try Task.checkCancellation()
            if window.lowerBound != position { file.framePosition = window.lowerBound }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(window.count))
            guard buffer.frameLength == window.count, let samples = buffer.floatChannelData?.pointee,
                  meter.observe(UnsafeBufferPointer(start: samples, count: window.count), rate: rate)
            else { throw Failure.unreadable }
            position = window.upperBound
        }
        guard let result = meter.result(for: track, duration: report.duration) else { throw Failure.unreadable }
        return result
    }
}
