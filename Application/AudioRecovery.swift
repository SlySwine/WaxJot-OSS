import AVFAudio
import Foundation

/// Recovery is reserved for interrupted or suspect captures. A normal Stop need
/// not decode hours of input again. Keep the journal until the copy is indexed.
enum AudioRecovery {
    static func recover(from source: URL, to destination: URL) async throws -> AudioIntegrity.Report {
        let job = Task.detached(priority: .utility) {
            try AudioIntegrity.publishCopy(from: source, to: destination) { copy, report in
                try verify(copy, against: report)
            }
        }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    /// Check the complete decoded length, never relying on a container's
    /// estimate or on just the first audible packet. No playback or audio session.
    static func verify(_ url: URL, against report: AudioIntegrity.Report) throws {
        let file = try AVAudioFile(forReading: url)
        defer { file.close() }
        let format = file.processingFormat
        guard format.sampleRate == Double(report.sampleRate),
              Int(format.channelCount) == report.channels,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768)
        else { throw AudioIntegrity.Failure.unreadable }
        var decoded: Int64 = 0
        while decoded < report.sampleFrames {
            try Task.checkCancellation()
            let count = min(Int64(pcm.frameCapacity), report.sampleFrames - decoded)
            try file.read(into: pcm, frameCount: AVAudioFrameCount(count))
            guard pcm.frameLength > 0 else { throw AudioIntegrity.Failure.unreadable }
            decoded += Int64(pcm.frameLength)
        }
        guard decoded == report.sampleFrames else { throw AudioIntegrity.Failure.unreadable }
    }
}
