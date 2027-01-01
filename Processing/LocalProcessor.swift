import AVFAudio
import CoreMedia
import Foundation
import Speech

/// File-based speech recognition. Neither transcriber sends recordings to a server.
enum LocalProcessor {
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    private enum Engine {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case let .speech(value): return value
            case let .dictation(value): return value
            }
        }

        func transcribe(_ file: AVAudioFile, duration: TimeInterval?) async throws -> [Quote] {
            switch self {
            case let .speech(value):
                return try await analyze(file, duration: duration, with: value) { $0.text }
            case let .dictation(value):
                return try await analyze(file, duration: duration, with: value) { $0.text }
            }
        }
    }

    static func transcribe(url: URL, language: String) async throws -> [Quote] {
        try await transcribe(url: url, language: language, allowAssetDownload: true)
    }

    static func transcribe(url: URL, language: String, allowAssetDownload: Bool) async throws -> [Quote] {
        try Task.checkCancellation()
        guard url.isFileURL else { throw Issue("Choose a recording saved on this iPhone.") }
        // A variable-rate ADTS file's bitrate estimate can be hours off.
        // Count complete packets without loading the recording into memory.
        var duration: TimeInterval?
        if url.pathExtension.lowercased() == "aac" {
            let report = try AudioIntegrity.inspect(url)
            guard report.isComplete else {
                throw Issue("The recording has incomplete audio. The original is still saved.")
            }
            duration = report.duration
        }
        try Task.checkCancellation()
        let locale = Locale(identifier: language)
        let name = Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
        let engine = try await selectEngine(for: locale, displayName: name, allowAssetDownload: allowAssetDownload)
        try Task.checkCancellation()
        // A speech asset download may outlive a discard. Hold no audio
        // descriptor during that wait, even if the request resists cancellation.
        let file = try AVAudioFile(forReading: url)
        defer { file.close() }
        if duration == nil && file.length <= 0 { throw Issue("The recording has no audio frames.") }
        let quotes = try await engine.transcribe(file, duration: duration)
        try Task.checkCancellation()
        guard !quotes.isEmpty else {
            throw Issue("No speech was recognized. Check the recording language and try again.")
        }
        return quotes
    }

    private static func selectEngine(for requested: Locale, displayName: String, allowAssetDownload: Bool) async throws -> Engine {
        // Never substitute a related language (for example, Croatian for Bosnian).
        let code = requested.language.languageCode
        var candidates: [Engine] = []
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested),
           locale.language.languageCode == code {
            candidates.append(.speech(SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [],
                attributeOptions: [.audioTimeRange]
            )))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: requested),
           locale.language.languageCode == code {
            candidates.append(.dictation(DictationTranscriber(
                locale: locale, contentHints: [.farField], transcriptionOptions: [.punctuation],
                reportingOptions: [], attributeOptions: [.audioTimeRange]
            )))
        }

        // Prefer an installed fallback to waiting for a download when offline.
        var downloadable: Engine?
        for candidate in candidates {
            try Task.checkCancellation()
            switch await AssetInventory.status(forModules: [candidate.module]) {
            case .installed: return candidate
            case .supported, .downloading:
                // Apple can report "supported" for an already usable shared model.
                // This query only returns a format for locally installed assets.
                if await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [candidate.module]) != nil {
                    return candidate
                }
                downloadable = downloadable ?? candidate
            default: break
            }
        }
        try Task.checkCancellation()
        guard let engine = downloadable else {
            throw Issue("This iPhone has no local speech model for \(displayName). The recording is saved.")
        }
        guard allowAssetDownload else { throw Issue("The \(displayName) speech model is not installed.") }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [engine.module]) {
                try Task.checkCancellation()
                try await request.downloadAndInstall()
            }
            try Task.checkCancellation()
            if await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [engine.module]) != nil {
                return engine
            }
        } catch {
            try Task.checkCancellation()
        }
        throw Issue("The \(displayName) speech model isn't ready. Check your connection and storage, then retry.")
    }

    private static func analyze<Module: SpeechModule>(
        _ file: AVAudioFile, duration: TimeInterval?, with module: Module,
        text: @Sendable (Module.Result) -> AttributedString
    ) async throws -> [Quote] {
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .utility, modelRetention: .whileInUse))
        let results = module.results
        return try await withTaskCancellationHandler {
            // Drain finalized results while the file adapter decodes and converts
            // audio. Keep only the text and offsets, never an array of PCM buffers.
            async let transcript = results.reduce(into: [Quote]()) { quotes, result in
                try Task.checkCancellation()
                guard result.isFinal else { return }
                quotes.append(contentsOf: passages(text(result), start: result.range.start.seconds))
            }
            do {
                try Task.checkCancellation()
                let lastSample = try await analyzer.analyzeSequence(from: file)
                try Task.checkCancellation()
                guard let lastSample, lastSample.seconds.isFinite else {
                    throw Issue("The recording has no readable audio frames.")
                }
                // The analyzer reports the time of the last *sample*, just before
                // the packet boundary. Never publish a silently truncated result.
                if let duration, abs(lastSample.seconds - duration) > 0.01 {
                    throw Issue("Speech analysis stopped before the full recording could be verified. Try again.")
                }
                try await analyzer.finalizeAndFinish(through: lastSample)
                let quotes = try await transcript
                try Task.checkCancellation()
                return quotes
            } catch {
                await analyzer.cancelAndFinishNow()
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// Cut long final results at timed word boundaries. Keep punctuation and original wording.
    static func passages(_ text: AttributedString, start: TimeInterval) -> [Quote] {
        var quotes: [Quote] = []
        var offset = start.isFinite ? max(0, start) : 0
        var buffer = ""
        func flush() {
            let words = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { quotes.append(Quote(offset: offset, text: words)) }
            buffer = ""
        }
        for run in text.runs {
            if let time = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]?.start.seconds,
               time.isFinite, time >= 0 {
                if time - offset >= 15 || buffer.utf8.count >= 320 { flush() }
                if buffer.isEmpty { offset = time }
            }
            buffer.append(contentsOf: text[run.range].characters)
        }
        flush()
        return quotes
    }
}
