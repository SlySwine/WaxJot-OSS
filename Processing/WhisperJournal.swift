import Foundation
import WaxJotWhisper

/// Only completed windows are appended. All mutations, including user-initiated
/// resets, share the same lock. An old worker cannot recreate a deleted journal.
final class WhisperJournal: @unchecked Sendable {
    static let shared = WhisperJournal(directory: URL.applicationSupportDirectory
        .appending(path: "WaxJot/WhisperCheckpoints", directoryHint: .isDirectory))

    private let directory: URL
    private let lock = NSLock()
    private var active: [UUID: UUID] = [:]

    init(directory: URL) { self.directory = directory }

    fileprivate struct Identity: Codable, Equatable, Sendable {
        let track: UUID
        let size: Int64
        let modified: Date
        let fileNumber: UInt64?
        let language: String
        let model: String
        let revision: String

        init(url: URL, track: UUID, language: String) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date else { throw AudioIntegrity.Failure.unreadable }
            self.track = track
            self.size = size.int64Value
            self.modified = modified
            self.fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            self.language = language
            self.model = WhisperModel.digest
            self.revision = "b5907-window-1"
        }
    }

    struct Job: Sendable {
        fileprivate let id = UUID()
        fileprivate let key: Identity
        fileprivate let source: URL
    }

    private struct Record: Codable {
        let key: Identity
        let point: WhisperCheckpoint
    }

    private func file(_ track: UUID) -> URL {
        directory.appendingPathComponent(track.uuidString).appendingPathExtension("jsonl")
    }

    func begin(url: URL, language: String) throws -> Job? {
        // Only WaxJot's UUID-named AAC recordings have resumable library identities.
        guard url.isFileURL, url.pathExtension.lowercased() == "aac",
              let track = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
        let job = Job(key: try Identity(url: url, track: track, language: language), source: url)
        lock.withLock { active[track] = job.id }
        return job
    }

    func isCurrent(_ job: Job) -> Bool {
        lock.withLock { active[job.key.track] == job.id }
    }

    func end(_ job: Job) {
        lock.withLock {
            if active[job.key.track] == job.id { active[job.key.track] = nil }
        }
    }

    private func withCurrent<T>(_ job: Job, operation: (URL) throws -> T) throws -> T {
        try lock.withLock {
            let key = job.key
            guard active[key.track] == job.id else { throw CancellationError() }
            guard (try? Identity(url: job.source, track: key.track, language: key.language)) == key else {
                try erase(key.track)
                throw AudioIntegrity.Failure.changed
            }
            return try operation(file(key.track))
        }
    }

    func resume(_ job: Job) async throws -> (duration: Double, points: [WhisperCheckpoint]) {
        // AAC packet counts remain accurate for silence, unlike bitrate-based duration estimates.
        let report = try AudioIntegrity.inspect(job.source)
        guard report.isComplete, report.duration > 0 else {
            throw WhisperModel.Issue("The recording contains incomplete AAC audio. Check the saved audio before retrying.")
        }
        try Task.checkCancellation()
        let points = try withCurrent(job) { url -> [WhisperCheckpoint] in
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let decoder = JSONDecoder()
            var points: [WhisperCheckpoint] = []
            var offset = data.startIndex
            while offset < data.endIndex, let end = data[offset...].firstIndex(of: 10) {
                try Task.checkCancellation()
                guard let record = try? decoder.decode(Record.self, from: data[offset..<end]),
                      record.key == job.key, record.point.index == points.count,
                      record.point.seconds > (points.last?.seconds ?? 0),
                      record.point.seconds <= report.duration + 0.1 else { break }
                points.append(record.point)
                offset = end + 1
            }
            // A crash can leave a torn last row. Never trust bytes past a missing or corrupt record.
            if offset == 0 { try erase(job.key.track) }
            else if offset < data.endIndex { try write(data.prefix(offset), to: url) }
            return points
        }
        return (report.duration, points)
    }

    func append(_ point: WhisperCheckpoint, for job: Job) throws {
        var data = try JSONEncoder().encode(Record(key: job.key, point: point))
        data.append(10)
        try withCurrent(job) { url in
            if point.index == 0 {
                var folder = directory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var flags = URLResourceValues()
                flags.isExcludedFromBackup = true
                try folder.setResourceValues(flags)
                #if os(iOS)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                      ofItemAtPath: folder.path)
                #endif
                try write(data, to: url)
            } else {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.synchronize()
            }
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    func discardSavedWork(_ job: Job) throws {
        try withCurrent(job) { _ in try erase(job.key.track) }
    }

    private func erase(_ track: UUID) throws {
        let url = file(track)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    func clear(_ track: UUID) -> Bool {
        lock.withLock {
            active[track] = nil
            do { try erase(track); return true }
            catch { return false }
        }
    }

    func prune(keeping tracks: Set<UUID>) {
        lock.withLock {
            active = active.filter { tracks.contains($0.key) }
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            else { return }
            for url in files where url.pathExtension == "jsonl" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                      !tracks.contains(id) else { continue }
                try? erase(id)
            }
        }
    }
}
