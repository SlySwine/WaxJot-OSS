import Foundation

extension LibraryIndex {
    /// Only scheduled rows get a migration scan at launch. New files and
    /// explicit transcription requests can check any original on demand.
    func uncheckedAudioTracks(for id: UUID, onLaunch: Bool = false) -> [RecordingTrack] {
        guard !onLaunch || backupHistory?[id] != nil || presets.contains(where: { $0.id == id }),
              !deleted.contains(id), let row = meetings.first(where: { $0.id == id }),
              !row.sample, !row.audioRetired, row.transcript.isEmpty, row.pendingWork != .notes else { return [] }
        return row.tracks.filter { $0.noSignal == nil }
    }

    /// nil means the decoder could not verify this file. Never infer silence
    /// from a protected, missing, truncated, or otherwise unreadable file.
    typealias SignalReading = (track: RecordingTrack, hasSignal: Bool?)

    mutating func recordAudioSignals(_ readings: [SignalReading], in id: UUID) {
        guard !deleted.contains(id), let i = meetings.firstIndex(where: { $0.id == id }),
              !meetings[i].sample, !meetings[i].audioRetired, meetings[i].transcript.isEmpty,
              meetings[i].pendingWork != .notes else { return }
        var row = meetings[i]
        let work = row.workToResume
        var failed = Set<UUID>()
        for (track, signal) in readings {
            guard track.noSignal == nil, let j = row.tracks.firstIndex(of: track) else { continue }
            guard let signal else { failed.insert(track.id); continue }
            row.tracks[j].noSignal = !signal
            // Untouched bytes keep their paid checkpoint. Never refresh the
            // inode, byte count, date or anything except the new annotation.
            if let saved = row.remoteJob?.sourceSnapshot, saved.meeting == id, saved.track == track {
                row.remoteJob?.sourceSnapshot = .init(meeting: id, track: row.tracks[j], inode: saved.inode,
                                                      bytes: saved.bytes, modified: saved.modified)
            }
        }
        guard row != meetings[i] || !failed.isEmpty else { return }
        let selected = row.remoteJob?.source ?? work?.requestedTrack
        let unusable = selected.map { failed.contains($0) } ?? !failed.isEmpty
        if row.silentSourceBlocksTranscription || unusable {
            let canChoose = selected == nil || (row.handoffPreference == true && row.remoteJob == nil)
            if canChoose, let alternate = row.tracks.first(where: { $0.noSignal == false }) {
                // A failed original remains unchecked for manual retry. Pin
                // the verified peer so the queue doesn't retry the same error.
                if let work, work != .notes {
                    row.pendingWork = work == .wordsOnly(work.requestedTrack)
                        ? .wordsOnly(alternate.id) : .transcribe(alternate.id)
                }
            } else if unusable {
                let names = Mic.allCases.filter { mic in
                    row.tracks.contains { $0.mic == mic && failed.contains($0.id) }
                }.map(\.rawValue).joined(separator: " and ")
                row.requireProcessingReview("Couldn’t check the \(names) audio. Unlock iPhone and try again.", at: .now)
            } else {
                row.requireProcessingReview(row.silentAudioStatus, at: .now)
            }
        }
        // A phone that yielded to the Watch has only the opening segment.
        // Keep the incomplete-recording warning even after audio retirement.
        if backupHistory?[id]?.entries.contains(where: { $0.event == .watchResumed }) == true,
           row.tracks.contains(where: { $0.mic == .phone && $0.noSignal == false }),
           !row.tracks.contains(where: { $0.mic == .watch && $0.noSignal == false }),
           row.tracks.contains(where: { $0.mic == .watch && ($0.noSignal == true || failed.contains($0.id)) }) {
            row.interrupted = true
        }
        row.handoffPreference = nil
        meetings[i] = row
    }

    /// Stop acknowledgement and file delivery are independent. A Watch can
    /// disappear after reporting that its mic was active. Let the queue check
    /// the existing transfer deadline for a finalized phone recording without
    /// treating the Watch as stopped or changing permission to process it.
    func canQueueSavedWork(_ id: UUID, watchSession: UUID?) -> Bool {
        guard watchSession == id else { return true }
        guard finished.contains(id), !deleted.contains(id),
              let row = meetings.first(where: { $0.id == id }), !row.sample else { return false }
        if row.workToResume == .notes { return !row.transcript.isEmpty }
        guard !row.audioRetired, row.tracks.count == 1, let phone = row.tracks.first,
              phone.mic == .phone else { return false }
        return row.watchTransferDeadline != nil || pendingStops.contains(id)
            || row.workToResume?.requestedTrack == phone.id || row.remoteJob?.source == phone.id
    }
}

extension Meeting {
    var needsSignalCheck: Bool {
        let selected = remoteJob?.source ?? pendingWork?.requestedTrack
        return tracks.contains { $0.noSignal == nil && (selected == nil || selected == $0.id) }
    }

    /// A paid or explicitly requested source must never silently change to
    /// another microphone. A new unbound job may use independent Watch audio.
    var silentSourceBlocksTranscription: Bool {
        hasOnlySilentAudio || tracks.contains {
            $0.noSignal == true && ($0.id == pendingWork?.requestedTrack || $0.id == remoteJob?.source)
        }
    }

    // Small files should arrive in the first minute. Longer recordings get up
    // to five minutes. The phone never polls the Watch or holds a power lease.
    mutating func allowWatchTransfer(confirmed: Bool, duration: TimeInterval, now: Date) {
        guard confirmed, !audioRetired, duration.isFinite, duration > 0,
              watchTransferDeadline == nil, !tracks.contains(where: { $0.mic == .watch }) else { return }
        watchTransferDeadline = now.addingTimeInterval(min(300, max(60, duration / 30)))
    }

    // A confirmed transfer can still be in transit after the user has
    // declined automatic processing and the Stop has been acknowledged.
    private func remainingWatchTransferTime(at now: Date) -> TimeInterval? {
        guard let deadline = watchTransferDeadline, !sample, !audioRetired,
              tracks.contains(where: { $0.mic == .phone }), !tracks.contains(where: { $0.mic == .watch })
        else { return nil }
        let seconds = deadline.timeIntervalSince(now)
        // A backwards wall-clock change must not strand a meeting.
        return seconds > 0 && seconds <= 300 ? seconds : nil
    }

    func awaitingWatchFile(at now: Date) -> Bool {
        remainingWatchTransferTime(at: now) != nil
    }

    mutating func requireProcessingReview(_ message: String, at now: Date) {
        pendingWork = nil
        status = message
        if !awaitingWatchFile(at: now) { watchTransferDeadline = nil }
    }

    func watchWait(at now: Date) -> TimeInterval? {
        guard let work = workToResume, work != .notes, work.requestedTrack == nil,
              remoteJob?.source == nil, remoteJob?.automatic != false else { return nil }
        return remainingWatchTransferTime(at: now)
    }

    var waitingForWatch: Bool { watchWait(at: Date()) != nil }

    /// A setup change, uncertain in-flight bill or restored text never qualifies
    /// for an automatic upload. The phone creates approvals, never the Watch.
    func canStartCloudJob(setup: UUID, since: Date?) -> Bool {
        guard !WatchIntentWindow.isLocalFixture(id), !sample, backupSourceID == nil || remoteJob != nil,
              let work = workToResume else { return false }
        if let job = remoteJob {
            guard job.setup == setup, !job.waitingForReply else { return false }
            if work == .notes || job.automatic != true { return true }
            if let id = job.source {
                // A remote job is bound to the one original microphone once
                // a request is sent. No late transfer can change its input.
                guard let since else { return false }
                return candidates.contains { $0.id == id && $0.started.timeIntervalSince(since) >= 0 }
            }
        }
        guard work != .notes, !audioRetired, !tracks.isEmpty, let since, started.timeIntervalSince(since) >= 0 else { return false }
        return tracks.allSatisfy { $0.started.timeIntervalSince(since) >= 0 }
    }

    /// Only the original private builds queued work by its displayed status.
    var workToResume: MeetingWork? {
        if let pendingWork {
            if pendingWork != .notes && (hasTranscriptEdits || silentSourceBlocksTranscription) { return nil }
            return pendingWork
        }
        switch status {
        case "Writing notes…" where !transcript.isEmpty: return .notes
        case "Waiting to process", "Transcribing…":
            return hasTranscriptEdits || silentSourceBlocksTranscription ? nil : .transcribe(nil)
        default: return nil
        }
    }

    var candidates: [RecordingTrack] {
        let selected = pendingWork?.requestedTrack
        return tracks.filter { $0.noSignal != true && (selected == nil || $0.id == selected) }
    }

    /// A second microphone can join until first transcription commits. Afterwards
    /// changing the source requires an explicit action, including for edited notes.
    func shouldRecompare(after snapshot: Self) -> Bool {
        transcript.isEmpty && workToResume?.requestedTrack == nil &&
            Set(tracks.map(\.id)) != Set(snapshot.tracks.map(\.id))
    }

    mutating func protectEdits(since original: Self) {
        guard let work = original.workToResume else { return }
        if transcript != original.transcript {
            pendingWork = nil
            remoteJob = nil
            status = "Your transcript edits were kept. Regenerate notes when ready."
        } else if notes != original.notes {
            switch work {
            case .notes:
                pendingWork = nil
                remoteJob = nil
                status = "Your notes were kept."
            case .transcribe(let id), .wordsOnly(let id):
                pendingWork = .wordsOnly(id)
            }
        }
    }
}
