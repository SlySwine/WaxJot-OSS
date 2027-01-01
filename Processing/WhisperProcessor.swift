import Foundation
import WaxJotWhisper

enum WhisperProcessor {
    typealias Progress = @MainActor @Sendable (Double) -> Void

    @discardableResult
    static func clearCheckpoint(for trackID: UUID) -> Bool {
        WhisperJournal.shared.clear(trackID)
    }

    static func pruneCheckpoints(keeping trackIDs: Set<UUID>) {
        WhisperJournal.shared.prune(keeping: trackIDs)
    }

    @MainActor
    static func transcribe(url: URL, language: String, progress: Progress? = nil) async throws -> [Quote] {
        try Task.checkCancellation()
        let code: String
        switch language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
        case "en": code = "en"
        case "es": code = "es"
        case "bs": code = "bs"
        case "auto", "mixed": code = "auto"
        default: throw WhisperModel.Issue("Choose English, Spanish, Bosnian or automatic language detection.")
        }
        let journal = WhisperJournal.shared
        let job = try journal.begin(url: url, language: language)
        defer { if let job { journal.end(job) } }
        let results: [WhisperSegment] = try await WhisperModelManager.shared.withModel { model in
            guard let job else {
                return try await WhisperEngine.transcribe(recording: url, model: model, language: code)
            }
            let state = try await journal.resume(job)
            try Task.checkCancellation()
            guard journal.isCurrent(job) else { throw CancellationError() }
            progress?(min(0.999, (state.points.last?.seconds ?? 0) / state.duration))
            let save: @Sendable (WhisperCheckpoint) throws -> Void = { point in
                try journal.append(point, for: job)
                if let progress {
                    let value = min(0.999, point.seconds / state.duration)
                    Task { @MainActor in
                        if journal.isCurrent(job) { progress(value) }
                    }
                }
            }
            do {
                return try await WhisperEngine.transcribe(recording: url, model: model, language: code,
                                                          resuming: state.points, checkpoint: save)
            } catch is InvalidWhisperCheckpoint {
                try journal.discardSavedWork(job)
                progress?(0)
                return try await WhisperEngine.transcribe(recording: url, model: model, language: code, checkpoint: save)
            }
        }
        try Task.checkCancellation()
        if let job { try journal.discardSavedWork(job) }
        progress?(1)
        guard !results.isEmpty else {
            throw WhisperModel.Issue("Whisper found no speech. Check the language and try again.")
        }
        return results.map { Quote(offset: $0.start, text: $0.text) }
    }
}
