import Foundation

/// Prepared on the transfer worker, committed serially with the library index.
/// Only replace an existing file if the incoming one contains every byte of it.
struct IncomingAudio: Sendable {
    struct Identity: Equatable, Sendable, Codable {
        let inode: UInt64
        let length: Int64
        let modified: Date

        init(_ url: URL) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let number = attrs[.systemFileNumber] as? NSNumber,
                  let bytes = attrs[.size] as? NSNumber,
                  let stamp = attrs[.modificationDate] as? Date else {
                throw AudioIntegrity.Failure.invalidDestination
            }
            inode = number.uint64Value
            length = bytes.int64Value
            modified = stamp
        }
    }

    private let source: URL
    let destination: URL
    private let received: Identity
    private let stored: Identity?
    let report: AudioIntegrity.Report
    let trimmedTail: Bool
    var duration: TimeInterval { report.duration }
    var isDuplicate: Bool { stored?.length == received.length }
    /// Rollback only owns a brand-new destination. A prefix or a duplicate can
    /// be the sole surviving local copy, even if the old index has no row.
    var newFileIdentity: Identity? { stored == nil ? received : nil }

    static func prepare(_ url: URL, to destination: URL) throws -> Self {
        try prepare(url, to: destination, verifiedInbox: nil)
    }

    /// Only a private, disposable transfer may lose a partial final packet.
    /// The sender's original and the existing library file are never trimmed.
    static func prepareInbox(_ url: URL, to destination: URL, duration: TimeInterval,
                             verify: (URL) throws -> Void) throws -> Self {
        let original = try Identity(url)
        try verify(url)
        return try prepare(url, to: destination, verifiedInbox: (original, duration))
    }

    private static func prepare(_ url: URL, to destination: URL,
                                verifiedInbox: (identity: Identity, duration: TimeInterval)?) throws -> Self {
        guard url.isFileURL, destination.isFileURL, url.standardizedFileURL != destination.standardizedFileURL
        else { throw AudioIntegrity.Failure.invalidDestination }
        var received = try Identity(url)
        if let verifiedInbox, received != verifiedInbox.identity { throw AudioIntegrity.Failure.changed }
        var report = try AudioIntegrity.inspect(url)
        let trimmed = !report.isComplete
        if trimmed {
            guard let verifiedInbox else { throw AudioIntegrity.Failure.unreadable }
            guard report.hasPartialTail, report.channels == 1,
                  verifiedInbox.duration > 0, verifiedInbox.duration <= report.durationIncludingTail else {
                throw AudioIntegrity.Failure.damaged
            }
            try Task.checkCancellation()
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            var info = stat()
            guard try Identity(url) == received, fstat(file.fileDescriptor, &info) == 0,
                  info.st_ino == received.inode, info.st_nlink == 1 else { throw AudioIntegrity.Failure.changed }
            try file.truncate(atOffset: UInt64(report.validBytes))
            try file.synchronize()
            received = try Identity(url)
            guard received.inode == verifiedInbox.identity.inode, received.length == report.validBytes else {
                throw AudioIntegrity.Failure.changed
            }
            report = try AudioIntegrity.inspect(url)
        }
        guard report.isComplete, report.channels == 1, report.byteCount == received.length
        else { throw AudioIntegrity.Failure.unreadable }

        var stored: Identity?
        if FileManager.default.fileExists(atPath: destination.path) {
            let previous = try Identity(destination)
            guard previous.inode != received.inode, previous.length <= received.length else {
                throw AudioIntegrity.Failure.invalidDestination
            }
            try checkPrefix(destination, of: url, count: previous.length)
            stored = previous
        }
        return Self(source: url, destination: destination, received: received, stored: stored,
                    report: report, trimmedTail: trimmed)
    }

    /// An older build may already have published a prefix and queued it.
    /// Verify the source still agrees before letting a receipt retire both.
    static func verifyRepair(_ repair: URL, from original: URL) throws {
        let source = try Identity(original)
        let copy = try Identity(repair)
        let report = try AudioIntegrity.inspect(original)
        guard report.isComplete || report.hasPartialTail, report.validBytes == copy.length else {
            throw AudioIntegrity.Failure.damaged
        }
        try checkPrefix(repair, of: original, count: copy.length)
        guard try Identity(original) == source, try Identity(repair) == copy else {
            throw AudioIntegrity.Failure.changed
        }
    }

    /// An interrupted repair can survive a crash while the source is
    /// replaced. A matching size alone cannot establish that this second
    /// copy still contains the same audio. The source may have a torn tail.
    static func verifyRollback(_ repair: URL, expected: Identity, source: URL) throws {
        let original = try Identity(source)
        guard original.length >= expected.length, original.inode != expected.inode else {
            throw AudioIntegrity.Failure.changed
        }
        try checkPrefix(repair, of: source, count: expected.length)
        guard try Identity(source) == original, try Identity(repair) == expected else {
            throw AudioIntegrity.Failure.changed
        }
    }

    private static func checkPrefix(_ prefix: URL, of file: URL, count: Int64) throws {
        let local = try FileHandle(forReadingFrom: prefix)
        defer { try? local.close() }
        let remote = try FileHandle(forReadingFrom: file)
        defer { try? remote.close() }
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            let size = min(128 * 1024, Int(remaining))
            try autoreleasepool {
                guard let bytes = try local.read(upToCount: size), bytes.count == size,
                      try remote.read(upToCount: size) == bytes else {
                    throw AudioIntegrity.Failure.invalidDestination
                }
            }
            remaining -= Int64(size)
        }
    }

    /// Called once on the main actor in the app. Both paths are private and
    /// live on the same volume, so publishing a longer copy is atomic.
    func install() throws {
        guard try Identity(source) == received else { throw AudioIntegrity.Failure.changed }
        if let stored {
            guard try Identity(destination) == stored else { throw AudioIntegrity.Failure.changed }
            if isDuplicate { return }
            guard rename(source.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }
}
