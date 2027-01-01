import Foundation

struct AudioCleanupPending: LocalizedError {
    var errorDescription: String? {
        "Temporary audio couldn’t be removed. Unlock your device and reopen WaxJot, then try again."
    }
}

extension Meeting {
    /// An absolute interval from the recording, independent of time zone,
    /// transcription delays, relaunch, retries or when Keep is turned off.
    var standardAudioExpiry: Date { started.addingTimeInterval(30 * 86_400) }

    var audioExpiry: Date? {
        guard !sample, !audioRetired, !tracks.isEmpty, keepAudio != true else { return nil }
        return standardAudioExpiry
    }

    /// Finishing recognition releases the upload checkpoint, not the recording.
    /// A separate text request may already be waiting for its reply.
    mutating func recordTranscriptSource() {
        guard !transcript.isEmpty else { return }
        if let source = tracks.first(where: { $0.id == sourceTrackID }) {
            transcribedOn = source.mic
        }
        if !tracks.isEmpty {
            recordedOn = Mic.allCases.filter { mic in tracks.contains { $0.mic == mic } }
        }
        watchTransferDeadline = nil
        if let job = remoteJob, job.source != nil {
            remoteJob = workToResume == .notes ? RemoteJob(setup: job.setup) : nil
        }
    }
}

extension LibraryIndex {
    /// Recovery journals can survive for days before the phone has space to
    /// repair them. Their original start date also counts towards the limit.
    func audioDeadlines(recovering: [CaptureJournal]) -> [UUID: Date] {
        var deadlines: [UUID: Date] = [:]
        for row in meetings { deadlines[row.id] = row.audioExpiry }
        let kept = Set(recovering.filter { $0.meeting.keepAudio == true }.map(\.meeting.id))
        for entry in recovering {
            let id = entry.meeting.id
            guard !kept.contains(id), !deleted.contains(id), !meetings.contains(where: { $0.id == id }) else { continue }
            let end = entry.meeting.standardAudioExpiry
            deadlines[id] = min(deadlines[id] ?? end, end)
        }
        return deadlines
    }

    /// A journal can be the only reference to an interrupted meeting. Install
    /// a tombstone for it in the same write, before removing its sidecar.
    mutating func retireAudio(for ids: Set<UUID>, recovering: [CaptureJournal], expired: Bool) {
        let entries = Dictionary(grouping: recovering.filter { ids.contains($0.meeting.id) },
                                 by: { $0.meeting.id })
        for id in ids where !deleted.contains(id) {
            let journals = entries[id] ?? []
            if !meetings.contains(where: { $0.id == id }), let entry = journals.first {
                var row = entry.meeting
                row.interrupted = true
                insert(entry.track, in: row)
                finished.insert(id)
            }
            retireAudio(for: id, including: journals.map(\.track.id), expired: expired)
        }
    }

    func audioRetired(for id: UUID) -> Bool {
        deleted.contains(id) || meetings.contains { $0.id == id && $0.audioRetired }
    }

    mutating func enqueueRemoval(_ track: RecordingTrack, for meeting: UUID? = nil) {
        pending.remove(track.id)
        var ids: Set<UUID> = [track.id]
        if let original = track.originalID { ids.insert(original) }
        enqueueFiles(ids, for: meeting)
    }

    private mutating func enqueueFiles(_ files: Set<UUID>, for meeting: UUID?) {
        guard !files.isEmpty else { return }
        awaitingDeletion.formUnion(files)
        guard let meeting else { return }
        if retiringAudio == nil { retiringAudio = [:] }
        retiringAudio?[meeting, default: []].formUnion(files)
    }

    /// Make the tombstone and list of every file to remove durable together.
    /// File removal and peer acknowledgements follow that commit.
    mutating func retireAudio(for id: UUID, including interrupted: [UUID] = [], expired: Bool = false) {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        retire(at: i, including: interrupted, expired: expired)
    }

    func pendingAudioRemoval(for meeting: UUID) -> Set<UUID> {
        retiringAudio?[meeting]?.intersection(awaitingDeletion) ?? []
    }

    mutating func finishRemoval(of files: Set<UUID>) {
        awaitingDeletion.subtract(files)
        guard var remaining = retiringAudio else { return }
        for (meeting, tracks) in remaining {
            let pending = tracks.intersection(awaitingDeletion)
            remaining[meeting] = pending.isEmpty ? nil : pending
        }
        retiringAudio = remaining.isEmpty ? nil : remaining
    }

    private mutating func retire(at i: Int, including interrupted: [UUID] = [], expired: Bool = false) {
        let tracks = meetings[i].tracks
        if !meetings[i].audioRetired, meetings[i].transcript.isEmpty {
            meetings[i].status = expired ? "Audio expired." : "Audio deleted."
            #if !os(watchOS)
            // Preserve completed sections only. An unanswered request is
            // neither a transcript nor permission to retry it after expiry.
            if let job = meetings[i].remoteJob, job.next > 0,
               let end = job.nextStart, end.isFinite, end > 0,
               let track = tracks.first(where: { $0.id == job.source }),
               job.words.allSatisfy({ $0.offset >= 0 && $0.offset < end }),
               TranscriptValidity.hasSpeech(job.words) {
                meetings[i].transcript = job.words
                meetings[i].transcribedOn = track.mic
                meetings[i].interrupted = true
                meetings[i].status += " The transcript is incomplete."
            }
            #endif
        }
        meetings[i].recordTranscriptSource()
        let id = meetings[i].id
        for track in tracks { enqueueRemoval(track, for: id) }
        enqueueFiles(Set(interrupted), for: id)
        if meetings[i].recordedDuration == nil { meetings[i].recordedDuration = meetings[i].duration }
        if meetings[i].recordedOn == nil {
            meetings[i].recordedOn = Mic.allCases.filter { mic in tracks.contains { $0.mic == mic } }
        }
        meetings[i].keepAudio = nil
        meetings[i].watchTransferDeadline = nil
        meetings[i].tracks.removeAll()
        meetings[i].sourceTrackID = nil
        meetings[i].sourceReason = nil
        if meetings[i].workToResume != .notes || meetings[i].transcript.isEmpty {
            meetings[i].pendingWork = nil
            meetings[i].remoteJob = nil
            if ["Transcribing…", "Waiting to process", "Writing notes…"].contains(meetings[i].status) {
                meetings[i].status = ""
            }
        }
    }

    /// Also migrates the first private builds on device without exporting data.
    mutating func applyRetention(on device: Mic, at now: Date = Date(), preservingTimer: UUID? = nil) {
        switch device {
        case .phone:
            // Keep the title while a pending cancellation can still warn the
            // owner. Keep the revision even after expiry to reject stale starts.
            for i in presets.indices where presets[i].cancelled && !presets[i].title.isEmpty {
                if presets[i].acknowledged || presets[i].end.timeIntervalSince(now) <= 0 {
                    presets[i].title = ""
                }
            }
            for i in meetings.indices {
                // Older deletions remain irreversible, even if the old build
                // crashed before unlinking its audio or a stray Keep flag exists.
                if meetings[i].audioRetired || meetings[i].tracks.contains(where: {
                    awaitingDeletion.contains($0.id) || ($0.originalID.map(awaitingDeletion.contains) ?? false)
                }) {
                    retire(at: i)
                } else if let expiry = meetings[i].audioExpiry, expiry.timeIntervalSince(now) <= 0 {
                    retire(at: i, expired: true)
                } else {
                    meetings[i].recordTranscriptSource()
                }
            }
        case .watch:
            for i in meetings.indices.reversed() {
                let meeting = meetings[i]
                let waiting = meeting.tracks.filter { pending.contains($0.id) }
                for track in meeting.tracks where !pending.contains(track.id) { enqueueRemoval(track) }
                if waiting.isEmpty {
                    finished.insert(meeting.id)
                    meetings.remove(at: i)
                } else {
                    meetings[i].tracks = waiting
                }
            }
            // An unacknowledged cancellation must still reach the other device.
            // Retain only a revision for expired, unfinished appointments.
            // A receipt for a previous file can arrive just before the
            // recorder's completion callback for the current appointment.
            for preset in presets where preset.id != preservingTimer &&
                preset.end.timeIntervalSince(now) <= 0 && !finished.contains(preset.id) {
                retireSchedule(preset)
            }
            let stopped = finished
            presets.removeAll { stopped.contains($0.id) && (!$0.cancelled || $0.acknowledged || $0.end.timeIntervalSince(now) <= 0) }
            if let history = backupHistory {
                let current = Set(presets.filter { !$0.cancelled && !stopped.contains($0.id) }.map(\.id))
                let retained = history.filter { current.contains($0.key) }
                backupHistory = retained.isEmpty ? nil : retained
            }
        }
    }
}

extension RecordingLibrary {
    #if !os(watchOS)
    /// The repair can be the only record of a meeting. Persist Keep in the
    /// parked journal until the meeting can be published in the library.
    func keepInterrupted(_ entry: CaptureJournal, at now: Date = Date()) throws -> CaptureJournal {
        let url = recoveryURL(entry.track.id)
        guard try byteCountIfPresent(at: url) != nil else { throw CocoaError(.fileReadNoSuchFile) }
        var saved = try JSONDecoder().decode(CaptureJournal.self, from: Data(contentsOf: url))
        guard saved.meeting.id == entry.meeting.id, saved.track == entry.track,
              saved.meeting.standardAudioExpiry.timeIntervalSince(now) > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        saved.meeting.keepAudio = true
        try write(saved, to: url)
        return saved
    }
    #endif

    /// fileExists can return false for inaccessible files. Unlink only the
    /// named files and acknowledge only success or a confirmed absence.
    func removeRetiredAudio(_ id: UUID) throws {
        let audio = folder.appendingPathComponent(id.uuidString).appendingPathExtension("aac")
        for url in [audio, recoveryURL(id)] {
            if unlink(url.path) != 0 {
                let code = errno
                guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        }
    }
}
