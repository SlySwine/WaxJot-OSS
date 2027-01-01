import Foundation

struct LibraryIndex: Codable, Equatable {
    #if !os(watchOS)
    var astraUsage: AstraUsage?
    #endif
    var meetings: [Meeting] = []
    var presets: [Preset] = []
    var backupHistory: [UUID: BackupHistory]?
    /// The Watch drops expired titles and times. Remember only the last
    /// revision, so a late copy cannot bring back an older, later start.
    var expiredRevisions: [UUID: Date]? = nil
    var finished: Set<UUID> = []
    var deleted: Set<UUID> = []
    var pending: Set<UUID> = []
    var awaitingDeletion: Set<UUID> = []
    /// Removed with the files. Older indexes only had the global retry set.
    var retiringAudio: [UUID: Set<UUID>]? = nil
    // Optional preserves the build 1 archive format.
    private var stops: Set<UUID>?
    var pendingStops: Set<UUID> { stops ?? [] }
    // Persist removal IDs in the same write as the local deletion. A crash
    // before the transport takes ownership must not lose part of a batch.
    private var removals: Set<UUID>?
    var pendingPeerRemovals: Set<UUID> { removals ?? [] }

    mutating func requestStop(_ id: UUID) {
        finished.insert(id)
        if stops == nil { stops = [] }
        stops?.insert(id)
    }

    mutating func confirmStop(_ id: UUID) {
        stops?.remove(id)
        if stops?.isEmpty == true { stops = nil }
    }

    func scheduled(for device: Mic) -> Self {
        var result = self
        result.presets = presets.filter { $0.includesRecorder(device) }
        return result
    }

    func needsRecovery(_ entry: CaptureJournal) -> Bool {
        guard !awaitingDeletion.contains(entry.track.id),
              !audioRetired(for: entry.meeting.id) else { return false }
        return !meetings.contains { meeting in
            meeting.tracks.contains { $0.id == entry.track.id || $0.originalID == entry.track.id }
        }
    }

    mutating func deleteMeeting(_ id: UUID, notifyPeer: Bool = false) {
        deleted.insert(id)
        if notifyPeer {
            if removals == nil { removals = [] }
            removals?.insert(id)
        }
        expiredRevisions?[id] = nil
        backupHistory?[id] = nil
        presets.removeAll { $0.id == id }
        for track in meetings.first(where: { $0.id == id })?.tracks ?? [] {
            pending.remove(track.id)
            awaitingDeletion.insert(track.id)
            if let original = track.originalID { awaitingDeletion.insert(original) }
        }
        meetings.removeAll { $0.id == id }
    }

    mutating func queuedPeerRemovals(_ ids: Set<UUID>) {
        removals?.subtract(ids)
        if removals?.isEmpty == true { removals = nil }
    }

    func revision(for id: UUID) -> Date? {
        presets.first(where: { $0.id == id })?.revision ?? expiredRevisions?[id]
    }

    /// A local edit supersedes the revision we actually saw, even if the
    /// other device's clock was slightly ahead of this one.
    func nextRevision(for id: UUID, at now: Date = Date()) -> Date {
        guard let previous = revision(for: id) else { return now }
        return max(now, previous.addingTimeInterval(0.001))
    }

    /// A disconnected Watch may have already started the old recording when
    /// an edit arrives. Retire that recording independently of the next one
    /// so even a late file or Stop cannot finish the replacement appointment.
    func scheduleEdit(_ draft: Preset, at now: Date = Date()) -> (saved: Preset, cancelled: Preset?) {
        var saved = draft
        saved.revision = nextRevision(for: draft.id, at: now)
        saved.acknowledged = false
        guard var previous = presets.first(where: { $0.id == draft.id }), previous.target.includes(.watch),
              previous.start != draft.start || previous.end != draft.end || previous.target != draft.target
        else { return (saved, nil) }
        previous.revision = saved.revision
        previous.cancelled = true
        previous.acknowledged = false
        saved.id = UUID()
        saved.revision = now
        return (saved, previous)
    }

    mutating func retireSchedule(_ preset: Preset) {
        if let latest = revision(for: preset.id), latest > preset.revision { return }
        if expiredRevisions == nil { expiredRevisions = [:] }
        expiredRevisions?[preset.id] = preset.revision
        backupHistory?[preset.id] = nil
        presets.removeAll { $0.id == preset.id }
    }

    mutating func merge(_ preset: Preset) -> Bool {
        if let expired = expiredRevisions?[preset.id] {
            guard expired < preset.revision else { return false }
            expiredRevisions?[preset.id] = nil
        }
        if let i = presets.firstIndex(where: { $0.id == preset.id }) {
            guard presets[i].revision < preset.revision else { return false }
            presets[i] = preset
        } else {
            presets.append(preset)
        }
        // A revised booking requires a fresh refusal. Old receipts must
        // not arm another device, even when just the title changed.
        backupHistory?[preset.id] = nil
        if (preset.usesPhoneBackup || preset.usesCalendarStart) && !preset.cancelled {
            noteBackup(.scheduled, for: preset.id, at: preset.revision)
        }
        return true
    }

    /// When the Watch takes over, its recording can arrive hours after
    /// the iPhone saves its segment. A Stop receipt is not an audio file.
    func waitingForPrimaryWatch(_ row: Meeting) -> Bool {
        hasPrimaryWatch(row.id) && row.tracks.contains { $0.mic == .phone } &&
            !row.tracks.contains { $0.mic == .watch }
    }

    private func hasPrimaryWatch(_ id: UUID) -> Bool {
        guard let history = backupHistory?[id], history.hasWatchAudio ||
                history.entries.contains(where: { $0.event == .watchResumed }) else { return false }
        return presets.contains { $0.id == id && $0.usesPhoneBackup && $0.revision == history.revision }
    }

    /// Run only for a new track. A repaired iPhone prefix may arrive before
    /// or after the Watch file. Never replace an explicit choice or checkpoint.
    private mutating func resolveBackupSource(at i: Int) {
        let row = meetings[i]
        // The Watch file itself can beat every live status report. Persist
        // its eligibility with the receipt so a relaunch cannot strand it.
        let watch = row.tracks.first(where: { $0.mic == .watch && $0.noSignal != true })
        let phone = row.tracks.first(where: { $0.mic == .phone && $0.noSignal != true })
        let replacesSilence = watch != nil && row.hasSilentPhoneTrack || phone != nil && row.hasSilentWatchTrack
        guard hasPrimaryWatch(row.id) || replacesSilence, row.tracks.contains(where: { $0.mic == .phone }),
              row.transcript.isEmpty, row.remoteJob == nil, row.sourceTrackID == nil,
              row.pendingWork?.requestedTrack == nil, row.pendingWork != .notes else { return }
        meetings[i].watchTransferDeadline = nil
        if let best = watch ?? (row.hasSilentWatchTrack ? phone : nil) {
            let keepNotes = row.pendingWork == .wordsOnly(nil) || row.notes != MeetingNotes()
            meetings[i].pendingWork = keepNotes ? .wordsOnly(best.id) : .transcribe(best.id)
            meetings[i].handoffPreference = best.noSignal == nil ? true : nil
            meetings[i].status = "Waiting to process"
        } else if row.hasOnlySilentAudio {
            meetings[i].requireProcessingReview(row.silentAudioStatus, at: .now)
        } else {
            meetings[i].pendingWork = nil
            meetings[i].status = "iPhone segment saved. Waiting for Watch audio."
        }
    }

    mutating func insert(_ track: RecordingTrack, in meeting: Meeting) {
        guard !audioRetired(for: meeting.id) else {
            enqueueRemoval(track, for: meeting.id)
            return
        }
        if let i = meetings.firstIndex(where: { $0.id == meeting.id }) {
            if meeting.interrupted == true { meetings[i].interrupted = true }
            if track.mic == .watch { meetings[i].watchTransferDeadline = nil }
            if !meetings[i].tracks.contains(where: { $0.id == track.id }) {
                meetings[i].tracks.append(track)
                resolveBackupSource(at: i)
            }
            meetings[i].started = min(meetings[i].started, track.started)
            // A second source can still be useful for playback. It must not
            // replace the transcript or create a second transcription job.
            meetings[i].recordTranscriptSource()
        } else {
            var item = meeting
            item.tracks = [track]
            #if !os(watchOS)
            if meetings.contains(where: { $0.backupSourceID == item.id }) {
                item.textExportID = UUID()
            }
            #endif
            meetings.append(item)
            resolveBackupSource(at: meetings.count - 1)
        }
        meetings.sort { $0.started > $1.started }
    }
}

struct CaptureJournal: Codable {
    var meeting: Meeting
    var track: RecordingTrack
    // Only native, future starts set this. A manual start can share a
    // scheduled meeting ID, so the ID alone is never evidence of standby.
    var standbyCreatedAt: Date? = nil

    /// Publishing an encoder flush as recovered audio retires the future
    /// meeting. Refuse to classify ambiguous, old or near-deadline journals.
    func isEarlyStandbyFlush(at url: URL, bytes: Int64, now: Date) -> Bool {
        guard let created = standbyCreatedAt, track.duration == 0,
              track.started == meeting.started, track.started.timeIntervalSince(now) > 2,
              now.timeIntervalSince(created) >= 0, bytes > 0, bytes <= 3 * 8191,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              modified.timeIntervalSince(created) >= -1, now.timeIntervalSince(modified) >= -1,
              track.started.timeIntervalSince(modified) > 2,
              let report = try? AudioIntegrity.inspect(url),
              report.byteCount == bytes, report.isComplete, report.sampleRate == 32_000,
              report.channels == 1 else { return false }
        if report.sampleFrames <= 3 * 1024 { return true }
        return track.mic == .watch && AudioIntegrity.isWatchStandbyPadding(at: url, report: report)
    }

    func repaired(id: UUID, duration: TimeInterval) -> RecordingTrack {
        RecordingTrack(id: id, mic: track.mic, started: track.started, duration: duration,
                       fileName: "\(id).aac", originalID: track.id)
    }
}

/// The sidecar precedes the first frame and survives until the database write has committed.
struct RecordingLibrary {
    let folder: URL
    var indexURL: URL { folder.appendingPathComponent("index.json") }
    var activeURL: URL { folder.appendingPathComponent("in-progress.json") }
    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("WaxJot", isDirectory: true)) {
        self.folder = folder
    }
    func prepare() throws {
        var dir = folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard try FileManager.default.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw CocoaError(.fileReadNoPermission) }
        #if os(iOS) || os(watchOS)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try dir.setResourceValues(attributes)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: dir.path)
        #endif
    }
    func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        #if os(iOS) || os(watchOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
    func load() throws -> LibraryIndex {
        try prepare()
        guard try byteCountIfPresent(at: indexURL) != nil else { return .init() }
        return try JSONDecoder().decode(LibraryIndex.self, from: Data(contentsOf: indexURL))
    }

    /// fileExists also returns false when a protected path is inaccessible.
    /// Never follow a link or treat a failed read as a new empty library.
    func byteCountIfPresent(at url: URL) throws -> Int64? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
        return info.st_size
    }
    func url(_ track: RecordingTrack) -> URL {
        // Do not trust a filename from a received manifest.
        folder.appendingPathComponent(track.id.uuidString).appendingPathExtension("aac")
    }
    func readJournal() throws -> CaptureJournal? {
        guard try byteCountIfPresent(at: activeURL) != nil else { return nil }
        return try JSONDecoder().decode(CaptureJournal.self, from: Data(contentsOf: activeURL))
    }
    func clearJournal() throws {
        if try byteCountIfPresent(at: activeURL) != nil {
            try FileManager.default.removeItem(at: activeURL)
        }
    }
    func recoveryURL(_ id: UUID) -> URL {
        folder.appendingPathComponent("recover-\(id.uuidString).json")
    }

    /// A new Start must never displace a prior unverified session. Rename its
    /// journal on the same volume, even if the disk is too full for a copy.
    func parkJournal() throws {
        guard let entry = try readJournal() else { return }
        let destination = recoveryURL(entry.track.id)
        if try byteCountIfPresent(at: destination) != nil {
            let saved = try JSONDecoder().decode(CaptureJournal.self, from: Data(contentsOf: destination))
            guard saved.meeting.id == entry.meeting.id, saved.track.id == entry.track.id else {
                throw CocoaError(.fileWriteFileExists)
            }
            try clearJournal()
        } else {
            try FileManager.default.moveItem(at: activeURL, to: destination)
        }
    }

    func pendingRecovery(excluding retired: Set<UUID> = []) throws -> [CaptureJournal] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        return try files.compactMap { url -> CaptureJournal? in
            let name = url.lastPathComponent
            guard name.hasPrefix("recover-"), name.hasSuffix(".json"),
                  let id = UUID(uuidString: String(name.dropFirst(8).dropLast(5))),
                  name == recoveryURL(id).lastPathComponent, !retired.contains(id) else { return nil }
            guard try byteCountIfPresent(at: url) != nil else { throw CocoaError(.fileReadNoSuchFile) }
            let entry = try decoder.decode(CaptureJournal.self, from: Data(contentsOf: url))
            guard entry.track.id == id else { throw CocoaError(.fileReadCorruptFile) }
            return entry
        }.sorted { $0.meeting.started < $1.meeting.started }
    }
    func discard(_ track: RecordingTrack) throws {
        let path = url(track)
        if try byteCountIfPresent(at: path) != nil {
            try FileManager.default.removeItem(at: path)
        }
    }
}

enum Admission {
    static func canStart(_ preset: Preset, at now: Date, index: LibraryIndex,
                         automatic: Bool, device: Mic) -> Bool {
        guard !WatchIntentWindow.isRetiredFixture(preset.id),
              !preset.cancelled, preset.start.timeIntervalSince(now) <= 0, now < preset.end,
              !index.deleted.contains(preset.id), !index.finished.contains(preset.id),
              let saved = index.presets.first(where: { $0.id == preset.id }),
              saved.revision == preset.revision, !saved.cancelled,
              saved.start == preset.start, saved.end == preset.end,
              saved.target == preset.target, saved.usesPhoneBackup == preset.usesPhoneBackup,
              saved.usesCalendarStart == preset.usesCalendarStart,
              index.permitsRecorder(for: saved, on: device, at: now) else { return false }
        return !automatic || now.timeIntervalSince(preset.start) < 30
    }
    static func acceptsCompanion(id: UUID, sent: Date, end: Date?, now: Date,
                                 index: LibraryIndex) -> Bool {
        guard (-3...8).contains(now.timeIntervalSince(sent)),
              !index.deleted.contains(id), !index.finished.contains(id) else { return false }
        if let end, end.timeIntervalSince(now) <= 0 { return false }
        if let preset = index.presets.first(where: { $0.id == id }) {
            return preset.target == .both && preset.end == end &&
                canStart(preset, at: now, index: index, automatic: false, device: .watch)
        }
        return end == nil
    }
}
