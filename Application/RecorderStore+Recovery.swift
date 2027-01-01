import Foundation

extension RecorderStore {
    /// Reconcile a crashed writer before any fresh Start can create a new journal.
    /// The potentially long decode happens on a worker only when the app is active.
    func recover() throws {
        if let active = try library.readJournal() {
            if index.audioRetired(for: active.meeting.id) {
                try library.discard(active.track)
                try library.clearJournal()
            } else if index.needsRecovery(active),
                      try library.byteCountIfPresent(at: audioURL(active.track)) != nil {
                try library.parkJournal()
            } else {
                try library.clearJournal()
            }
        }
        let work = try library.pendingRecovery(excluding: index.awaitingDeletion)
        var queue: [CaptureJournal] = []
        for entry in work {
            if index.audioRetired(for: entry.meeting.id) {
                try library.discard(entry.track)
            }
            guard index.needsRecovery(entry) else {
                try? FileManager.default.removeItem(at: library.recoveryURL(entry.track.id))
                continue
            }
            let url = audioURL(entry.track)
            guard let bytes = try library.byteCountIfPresent(at: url) else { continue }
            if bytes == 0 || entry.isEarlyStandbyFlush(at: url, bytes: bytes, now: .now) {
                // Keep the marker through any access error, even on a failed start.
                try library.discard(entry.track)
                try FileManager.default.removeItem(at: library.recoveryURL(entry.track.id))
                continue
            }
            queue.append(entry)
        }
        let ids = Set(queue.map { $0.meeting.id })
        if !ids.isSubset(of: index.finished) {
            guard commit({ $0.finished.formUnion(ids) }) else { throw CocoaError(.fileWriteUnknown) }
        }
        recoveryQueue = queue
    }

    func preserveUnverifiedRecording() {
        do {
            try recover()
            message = recoveryQueue.isEmpty
                ? "No playable audio was written. Check microphone access and available storage."
                : "The recording was interrupted. The original audio is safe while WaxJot checks it."
        } catch {
            blocked = true
            message = "Couldn’t preserve the recovery record. Free some space, then reopen WaxJot."
        }
    }

    func discardInterrupted(_ entry: CaptureJournal) {
        let id = entry.track.id
        guard !busy, currentID == nil,
              recoveryQueue.contains(where: { $0.track.id == id }),
              index.needsRecovery(entry) else { return }
        guard commit({ idx in
            idx.finished.insert(entry.meeting.id)
            idx.enqueueRemoval(entry.track, for: entry.meeting.id)
        }) else { return }
        if recoveringID == id { recoveryWork?.cancel() }
        recoveryQueue.removeAll { $0.track.id == id }
        failedRecovery.remove(id)
        cleanUp()
        resumeRecovery()
    }

    func retryRecovery() {
        failedRecovery.removeAll()
        resumeRecovery()
    }

    #if os(iOS)
    func keepInterrupted(_ entry: CaptureJournal) {
        expireAudio()
        guard !busy, currentID == nil, recoveringID == nil,
              !meetings.contains(where: { $0.id == entry.meeting.id }),
              let i = recoveryQueue.firstIndex(where: { $0.track.id == entry.track.id }) else { return }
        do {
            recoveryQueue[i] = try library.keepInterrupted(entry)
            scheduleAudioExpiry()
        } catch {
            message = "Couldn’t save Keep audio. Free some space and try again before the deletion date."
        }
    }
    #endif

    func resumeRecovery() {
        #if os(iOS)
        expireAudio()
        #endif
        guard active, !busy, !blocked, currentID == nil, recoveryWork == nil,
              let entry = recoveryQueue.first(where: { !failedRecovery.contains($0.track.id) }) else { return }
        let trackID = entry.track.id
        let source = audioURL(entry.track)
        let targetID = UUID()
        let staging = library.repairStagingURL(targetID)
        recoveringID = trackID
        recoveryWork = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.recoveringID = nil
                self.recoveryWork = nil
                self.resumeRecovery()
                #if os(iOS)
                self.processNext()
                #endif
            }
            do {
                try Task.checkCancellation()
                let report = try await AudioRecovery.recover(from: source, to: staging)
                defer { try? FileManager.default.removeItem(at: staging) }
                try Task.checkCancellation()
                guard self.index.needsRecovery(entry) else {
                    self.recoveryQueue.removeAll { $0.track.id == trackID }
                    return
                }
                guard self.recoveryQueue.contains(where: { $0.track.id == trackID }) else { return }
                var meeting = entry.meeting
                #if os(iOS)
                if self.recoveryQueue.contains(where: { $0.meeting.id == meeting.id && $0.meeting.keepAudio == true }) {
                    meeting.keepAudio = true
                }
                #endif
                meeting.interrupted = true
                meeting.status = "Recovered audio. Check the ending."
                if self.device == .phone { meeting.pendingWork = .transcribe(nil) }
                let track = entry.repaired(id: targetID, duration: report.duration)
                let copy = AudioPublication(meeting: meeting.id, target: targetID, original: trackID,
                                            identity: try IncomingAudio.Identity(staging))
                try self.library.publish(copy, index: self.index) {
                    try FileManager.default.moveItem(at: staging, to: self.audioURL(track))
                } commit: {
                    self.commit { value in
                        value.insert(track, in: meeting)
                        value.finished.insert(meeting.id)
                        if self.device == .watch { value.pending.insert(track.id) }
                    }
                }
                self.recoveryQueue.removeAll { $0.track.id == trackID }
                try? FileManager.default.removeItem(at: self.library.recoveryURL(trackID))
                self.message = "Recovered \(WaxJotDial.timer(track.duration)) of audio. Check the ending."
                #if os(watchOS)
                self.retryTransfers()
                #else
                self.expireAudio()
                self.checkAudioSignal(meeting.id)
                // queue() creates work even when there was none. A repaired
                // phone segment stays local until the primary track arrives.
                if let saved = self.meetings.first(where: { $0.id == meeting.id }),
                   saved.transcript.isEmpty, !saved.audioRetired,
                   !self.index.waitingForPrimaryWatch(saved) {
                    self.queue(meeting.id)
                }
                #endif
            } catch {
                guard !Task.isCancelled else { return }
                self.failedRecovery.insert(trackID)
                if case AudioIntegrity.Failure.damaged = error {
                    self.message = error.localizedDescription
                } else {
                    self.message = "Couldn’t recover the recording yet. The original is still saved. Check storage and retry."
                }
            }
        }
    }
}
