import Foundation

/// A repair still has its local source. An incoming file still has its
/// unacknowledged source on the Watch. This marker owns only the new copy
/// between a same-volume rename and the atomic index write.
struct AudioPublication: Codable {
    let meeting: UUID
    let target: UUID
    let original: UUID?
    let identity: IncomingAudio.Identity
}

extension RecordingLibrary {
    func repairStagingURL(_ id: UUID) -> URL {
        folder.appendingPathComponent(".recovery-\(id).aac")
    }

    func publicationURL(_ id: UUID) -> URL {
        folder.appendingPathComponent(".publishing-\(id).json")
    }

    /// Call on the same serial executor as the index commit. No suspension
    /// points between installing a verified file and committing its row.
    func publish(_ copy: AudioPublication, index: LibraryIndex,
                 install: () throws -> Void, commit: () -> Bool) throws {
        let marker = publicationURL(copy.target)
        let fm = FileManager.default
        guard try byteCountIfPresent(at: marker) == nil,
              try byteCountIfPresent(at: audioFile(copy.target)) == nil,
              try !isClaimed(copy.target, in: index),
              try readJournal()?.track.id != copy.target else {
            throw CocoaError(.fileWriteFileExists)
        }
        // A new phone may not have an index until its very first handoff.
        // Never interpret a missing index on recovery as permission to unlink.
        if try byteCountIfPresent(at: indexURL) == nil { try write(index, to: indexURL) }
        try write(copy, to: marker)
        do {
            try install()
            guard commit() else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            // In particular, don't unlink a different file that won a rename
            // race. If rollback itself fails, keep the marker for next launch.
            try rollback(copy, index: index)
            try fm.removeItem(at: marker)
            throw error
        }
        // The index now owns the bytes. A leftover marker is safe to replay.
        try? fm.removeItem(at: marker)
    }

    /// Startup only, before any new writers or transfer callbacks. A failed
    /// unlink leaves a retryable marker. Never sweep arbitrary UUID files,
    /// legacy orphan files, or a file whose identity cannot be confirmed.
    func reconcilePublications(in index: LibraryIndex) throws -> Bool {
        let fm = FileManager.default
        let active = try readJournal()?.track.id
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var complete = true
        for file in files {
            let name = file.lastPathComponent
            do {
                if name.hasPrefix(".recovery-"), name.hasSuffix(".aac"),
                   let id = UUID(uuidString: String(name.dropFirst(10).dropLast(4))),
                   repairStagingURL(id).lastPathComponent == name {
                    // AudioIntegrity only creates this reserved name for a
                    // scratch copy. Never recurse into a directory or symlink.
                    _ = try IncomingAudio.Identity(file)
                    try fm.removeItem(at: file)
                } else if name.hasPrefix(".publishing-"), name.hasSuffix(".json") {
                    _ = try IncomingAudio.Identity(file)
                    let copy = try JSONDecoder().decode(AudioPublication.self, from: Data(contentsOf: file))
                    guard publicationURL(copy.target).lastPathComponent == name,
                          try byteCountIfPresent(at: indexURL) != nil else {
                        complete = false
                        continue
                    }
                    if active != copy.target, try !isClaimed(copy.target, in: index) {
                        try rollback(copy, index: index)
                    }
                    try fm.removeItem(at: file)
                }
            } catch {
                complete = false
            }
        }
        return complete
    }

    private func isClaimed(_ id: UUID, in index: LibraryIndex) throws -> Bool {
        if index.pending.contains(id) || index.awaitingDeletion.contains(id)
            || index.meetings.contains(where: { $0.tracks.contains { $0.id == id || $0.originalID == id } }) {
            return true
        }
        return try byteCountIfPresent(at: recoveryURL(id)) != nil
    }

    private func audioFile(_ id: UUID) -> URL {
        folder.appendingPathComponent("\(id).aac")
    }

    private func rollback(_ copy: AudioPublication, index: LibraryIndex) throws {
        let file = audioFile(copy.target)
        guard try byteCountIfPresent(at: file) != nil else { return }
        let identity = try IncomingAudio.Identity(file)
        guard identity == copy.identity else { throw AudioIntegrity.Failure.changed }
        if let source = copy.original, !index.audioRetired(for: copy.meeting),
           !index.awaitingDeletion.contains(source) {
            // A repair must never be deleted if it may now be the only
            // surviving untranscribed audio.
            guard source != copy.target else { throw AudioIntegrity.Failure.changed }
            try IncomingAudio.verifyRollback(file, expected: identity, source: audioFile(source))
        }
        try FileManager.default.removeItem(at: file)
    }
}
