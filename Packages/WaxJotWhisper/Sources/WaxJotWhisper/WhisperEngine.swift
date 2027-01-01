import Foundation
import whisper

enum WhisperFailure: LocalizedError {
    case audio, model, decoding, language

    var errorDescription: String? {
        switch self {
        case .audio: return "Couldn't read this recording for local transcription."
        case .model: return "Couldn't load the multilingual Whisper model. Check the download and try again."
        case .decoding: return "Whisper couldn't finish transcribing this recording. The audio is saved."
        case .language: return "Choose English, Spanish, Bosnian or automatic language detection."
        }
    }
}

/// One context per recording on a serial queue. Nothing keeps the model resident after the job.
public enum WhisperEngine {
    private static let queue = DispatchQueue(label: "WaxJot.Whisper", qos: .utility)

    public static func transcribe(
        recording: URL, model: URL, language: String,
        resuming: [WhisperCheckpoint] = [],
        checkpoint: (@Sendable (WhisperCheckpoint) throws -> Void)? = nil
    ) async throws -> [WhisperSegment] {
        guard ["en", "es", "bs", "auto"].contains(language) else { throw WhisperFailure.language }
        guard model.isFileURL else { throw WhisperFailure.model }
        let stop = StopFlag()
        let result: [WhisperSegment] = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try run(recording: recording, model: model, language: language, stop: stop,
                                resuming: resuming, checkpoint: checkpoint)
                    })
                }
            }
        } onCancel: {
            stop.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private static func run(
        recording: URL, model: URL, language: String, stop: StopFlag,
        resuming: [WhisperCheckpoint], checkpoint: (@Sendable (WhisperCheckpoint) throws -> Void)?
    ) throws -> [WhisperSegment] {
        try stop.check()
        let reader = try RecordingWindows(url: recording)
        var result: [WhisperSegment] = []
        var previousEnd: TimeInterval = 0
        // Recreate the resampler's exact position without running the model over completed
        // windows. Seeking by compressed duration can be inaccurate for variable-rate ADTS.
        for (index, saved) in resuming.enumerated() {
            try stop.check()
            guard let window = try reader.next(), saved.matches(window, index: index, nextFrame: reader.nextFrame)
            else { throw InvalidWhisperCheckpoint() }
            result.append(contentsOf: saved.segments)
            previousEnd = window.end
        }
        try stop.check()
        guard let first = try reader.next() else { return result.sorted { $0.start < $1.start } }
        whisper_log_set({ _, _, _ in }, nil)
        var options = whisper_context_default_params()
        options.use_gpu = false // CPU and Accelerate also work when iOS restricts Metal.
        guard let context = model.path.withCString({ whisper_init_from_file_with_params($0, options) }) else {
            throw WhisperFailure.model
        }
        defer { whisper_free(context) }
        guard whisper_is_multilingual(context) != 0 else { throw WhisperFailure.model }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = min(4, max(1, Int32(ProcessInfo.processInfo.activeProcessorCount) - 1))
        params.translate = false
        params.no_context = true
        params.no_timestamps = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_realtime = false
        params.print_special = false
        params.max_initial_ts = 0 // Don't force the first timestamp into the first second of a quiet window.
        // "auto" detects the language for each call. detect_language=true instead exits before decoding.
        params.detect_language = false
        params.abort_callback_user_data = Unmanaged.passUnretained(stop).toOpaque()
        params.abort_callback = { pointer in
            guard let pointer else { return true }
            return Unmanaged<StopFlag>.fromOpaque(pointer).takeUnretainedValue().cancelled
        }

        var index = resuming.count
        try language.withCString { code in
            params.language = code
            var next: RecordingWindows.Window? = first
            while let window = next {
                try stop.check()
                let originalCount = result.count
                for range in window.decoderRanges(automatic: language == "auto") {
                    try stop.check()
                    let origin = window.start + Double(range.lowerBound) / Double(RecordingWindows.rate)
                    let edge = window.start + Double(range.upperBound) / Double(RecordingWindows.rate)
                    let status = window.samples[range].withUnsafeBufferPointer { pcm in
                        whisper_full(context, params, pcm.baseAddress, Int32(pcm.count))
                    }
                    try stop.check()
                    guard status == 0 else { throw WhisperFailure.decoding }
                    for index in 0..<whisper_full_n_segments(context) {
                        guard let raw = whisper_full_get_segment_text(context, index) else { continue }
                        let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        // whisper.cpp returns centiseconds relative to this decoder call.
                        let start = origin + max(0, Double(whisper_full_get_segment_t0(context, index)) / 100)
                        guard start < edge else { continue }
                        let end = origin + Double(whisper_full_get_segment_t1(context, index)) / 100
                        let item = WhisperSegment(start: start, end: max(start, min(edge, end)), text: text)
                        append(item, overlappingUntil: previousEnd, to: &result)
                    }
                }
                try stop.check()
                if let checkpoint {
                    try checkpoint(WhisperCheckpoint(index: index, window: window, nextFrame: reader.nextFrame,
                                                     segments: Array(result.dropFirst(originalCount))))
                }
                previousEnd = window.end
                index += 1
                try stop.check()
                next = try reader.next()
            }
        }
        try stop.check()
        return result.sorted { $0.start < $1.start }
    }

    static func append(_ item: WhisperSegment, overlappingUntil limit: TimeInterval, to result: inout [WhisperSegment]) {
        guard let last = result.last, item.start < limit, item.start < last.end else {
            result.append(item)
            return
        }
        // Only trim an exact word sequence in the shared second. Keep intentional repetitions elsewhere.
        let before = last.text.split(whereSeparator: \.isWhitespace).suffix(10)
        let after = item.text.split(whereSeparator: \.isWhitespace)
        func normalized(_ word: Substring) -> String {
            word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;“”«»"))
        }
        for n in stride(from: min(before.count, after.count), through: 1, by: -1) {
            guard n >= 2 || item.end <= last.end else { break }
            let words = before.suffix(n).map(normalized)
            guard !words.contains(""), words == after.prefix(n).map(normalized) else { continue }
            guard n < after.count else { return }
            let kept = String(item.text[after[n].startIndex...])
            result.append(WhisperSegment(start: item.start, end: item.end, text: kept))
            return
        }
        result.append(item)
    }
}

/// The decoder can call this from its own worker threads, outside Swift's task context.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }
    func check() throws { if cancelled { throw CancellationError() } }
}
