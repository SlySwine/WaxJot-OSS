import Combine
import CryptoKit
import Foundation

/// The only network operation for Whisper is the model download requested from Settings.
/// The recorder, transcript and meeting metadata never enter this component.
@MainActor
final class WhisperModelManager: ObservableObject {
    static let shared = WhisperModelManager()
    @Published private(set) var installed = WhisperModel.hasExpectedSize(at: WhisperModel.local)
    @Published private(set) var progress: Double?
    @Published private(set) var error: String?
    private var transfer: Task<Void, Never>?
    private var readers = 0

    private init() {}

    func download() {
        guard transfer == nil, !installed else { return }
        error = nil
        progress = 0
        transfer = Task {
            let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer {
                try? FileManager.default.removeItem(at: staging)
                installed = WhisperModel.hasExpectedSize(at: WhisperModel.local)
                progress = nil
                transfer = nil
            }
            do {
                try Task.checkCancellation()
                try await fetch(into: staging)
                try await WhisperModel.verify(staging)
                try Task.checkCancellation()
                try WhisperModel.install(staging)
            } catch {
                guard !Task.isCancelled else { return }
                if let issue = error as? WhisperModel.Issue {
                    self.error = issue.localizedDescription
                } else {
                    self.error = "Couldn't install Whisper. Check your connection and available storage, then retry."
                }
            }
        }
    }

    func cancel() {
        transfer?.cancel()
    }

    func remove() {
        guard transfer == nil else { return }
        guard readers == 0 else {
            error = "Whisper is transcribing a recording. Wait for it to finish before removing the model."
            return
        }
        do {
            let url = WhisperModel.local
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            installed = false
            error = nil
        } catch {
            self.error = "Couldn't remove the Whisper model. Try again."
        }
    }

    func withModel<T: Sendable>(_ body: @MainActor (URL) async throws -> T) async throws -> T {
        installed = WhisperModel.hasExpectedSize(at: WhisperModel.local)
        guard installed else {
            throw WhisperModel.Issue("Download Whisper in Settings to transcribe this recording on your iPhone.")
        }
        readers += 1
        defer { readers -= 1 }
        try await WhisperModel.verify(WhisperModel.local)
        return try await body(WhisperModel.local)
    }

    private func fetch(into staging: URL) async throws {
        let (events, updates) = AsyncThrowingStream<Double, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let delegate = ModelTransfer(destination: staging, updates: updates)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 3_600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: WhisperModel.remote).resume()
        for try await fraction in events {
            try Task.checkCancellation()
            if fraction == 1 || fraction - (progress ?? 0) >= 0.002 { progress = fraction }
        }
        try Task.checkCancellation()
    }
}

enum WhisperModel {
    // Immutable Hugging Face revision and its Git LFS object identity. Multilingual, never .en.
    static let remote = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin")!
    static let bytes = 574_041_195
    static let digest = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    static let local = URL.applicationSupportDirectory.appending(path: "WhisperModels/ggml-large-v3-turbo-q5_0.bin")

    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
        static let invalid = Issue("Whisper failed its integrity check. Remove the model if installed and download it again.")
    }

    static func hasExpectedSize(at url: URL) -> Bool {
        let info = try? FileManager.default.attributesOfItem(atPath: url.path)
        return info?[.type] as? FileAttributeType == .typeRegular && (info?[.size] as? NSNumber)?.intValue == bytes
    }

    /// Never load an incomplete or unverified file into the native decoder.
    static func verify(_ url: URL) async throws {
        try Task.checkCancellation()
        guard hasExpectedSize(at: url) else { throw Issue.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try autoreleasepool(invoking: { try file.read(upToCount: 1 << 20) }), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == digest else { throw Issue.invalid }
    }

    static func install(_ staging: URL) throws {
        let manager = FileManager.default
        var folder = local.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        if manager.fileExists(atPath: local.path) {
            _ = try manager.replaceItemAt(local, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: local)
        }
    }
}

private final class ModelTransfer: NSObject, URLSessionDownloadDelegate {
    let destination: URL
    let updates: AsyncThrowingStream<Double, Error>.Continuation

    init(destination: URL, updates: AsyncThrowingStream<Double, Error>.Continuation) {
        self.destination = destination
        self.updates = updates
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, let host = url.host?.lowercased(), url.scheme == "https",
              host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
        else { completionHandler(nil); return }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= WhisperModel.bytes else {
            updates.finish(throwing: WhisperModel.Issue.invalid)
            downloadTask.cancel()
            return
        }
        updates.yield(Double(totalBytesWritten) / Double(WhisperModel.bytes))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
                throw WhisperModel.Issue("Couldn't retrieve Whisper from Hugging Face. Try again later.")
            }
            try FileManager.default.moveItem(at: location, to: destination)
            if case .terminated = updates.yield(1) { try? FileManager.default.removeItem(at: destination) }
        } catch { updates.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        updates.finish(throwing: error)
    }
}
