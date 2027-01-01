import Foundation

extension RecorderStore {
    /// Coalesce checks per meeting, including any peer or repaired track
    /// arriving during decoding. Pending work survives a suspended check.
    func checkAudioSignal(_ id: UUID, onLaunch: Bool = false) {
        guard audioSignalChecks[id] == nil,
              !index.uncheckedAudioTracks(for: id, onLaunch: onLaunch).isEmpty else { return }
        audioSignalChecks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.audioSignalChecks[id] = nil
                self.processNext()
            }
            var readings: [LibraryIndex.SignalReading] = []
            while let track = self.index.uncheckedAudioTracks(for: id).first(where: { track in
                !readings.contains { $0.track == track }
            }) {
                let signal = try? await TrackSelection.hasSignal(self.audioURL(track))
                guard !Task.isCancelled else { return }
                readings.append((track, signal))
            }
            let current = self.index.uncheckedAudioTracks(for: id)
            guard readings.contains(where: { current.contains($0.track) }) else { return }
            guard self.commit({ $0.recordAudioSignals(readings, in: id) }) else {
                self.backlog.removeAll { $0 == id }
                return
            }
            if let row = self.meetings.first(where: { $0.id == id }), row.hasOnlySilentAudio {
                self.message = row.silentAudioStatus
            }
        }
    }

    func retryNotes(_ meeting: Meeting) {
        guard canRetry(meeting), var job = meetings.first(where: { $0.id == meeting.id }),
              !job.transcript.isEmpty else { return }
        guard prepareRetry(&job) else { return }
        job.pendingWork = .notes
        job.status = "Writing notes…"
        guard update(job) else { return }
        queue(job.id, force: true)
    }

    func canRetry(_ meeting: Meeting) -> Bool {
        !meeting.sample && currentID != meeting.id && processing[meeting.id] == nil &&
            (!backlog.contains(meeting.id) ||
             (meeting.waitingForWatch && index.canQueueSavedWork(meeting.id, watchSession: otherID)))
    }

    func retry(_ meeting: Meeting, using source: UUID? = nil, confirming action: AudioRetry) {
        guard canRetry(meeting), var job = meetings.first(where: { $0.id == meeting.id }),
              !job.audioRetired, job.transcript.isEmpty, !job.hasTranscriptEdits else { return }
        job.handoffPreference = nil
        job.pendingWork = job.notes == MeetingNotes() ? .transcribe(source) : .wordsOnly(source)
        guard !job.candidates.isEmpty else {
            if job.hasSilentAudio { message = job.silentAudioStatus }
            return
        }
        guard prepareRetry(&job, audio: action) else { return }
        for track in job.tracks { WhisperProcessor.clearCheckpoint(for: track.id) }
        job.watchTransferDeadline = nil
        job.language = language
        job.status = "Waiting to process"
        guard update(job) else { return }
        queue(job.id, force: true)
    }

    /// Invoked only from a confirmed action in MeetingDetail.
    private func prepareRetry(_ meeting: inout Meeting, audio: AudioRetry? = nil) -> Bool {
        guard let setup = processingSetup else { message = ProcessingAccessError.missing.localizedDescription; return false }
        do { try verifyPlan(setup) }
        catch { message = error.localizedDescription; return false }
        if let audio,
           audio != meeting.audioRetry(setup: setup.id, using: meeting.workToResume?.requestedTrack, library: library) {
            message = "The recording changed. Review the transcription request again."
            return false
        }
        if !setup.remote {
            meeting.remoteJob = nil
        } else if case .resume? = audio {
            meeting.remoteJob?.waitingForReply = false
            meeting.remoteJob?.automatic = false
        } else {
            meeting.remoteJob = RemoteJob(setup: setup.id, automatic: audio == nil ? nil : false)
        }
        return true
    }

    func queue(_ id: UUID, force: Bool = false) {
        guard !WatchIntentWindow.isLocalFixture(id) else { return }

        guard var job = meetings.first(where: { $0.id == id }), !job.sample,
              (job.workToResume == .notes && !job.transcript.isEmpty) ||
                (!job.audioRetired && !job.tracks.isEmpty && job.transcript.isEmpty &&
                 !job.silentSourceBlocksTranscription) else { return }
        // A late file cannot replay a sent request. A failed manual attempt
        // can also leave an approval with no source yet. Only its original
        // pending work carries the microphone choice the user confirmed.
        if !force, let approval = job.remoteJob {
            guard approval.source == nil, approval.automatic == true || job.pendingWork != nil else { return }
        }
        if let task = processing[id] {
            // A late Watch receipt can change the best source while the first is processing.
            guard job.transcript.isEmpty, job.workToResume?.requestedTrack == nil else { return }
            task.cancel()
        }
        if job.pendingWork == nil {
            job.pendingWork = job.notes == MeetingNotes() ? .transcribe(nil) : .wordsOnly(nil)
            guard update(job) else { return }
        }
        if !backlog.contains(id) { backlog.append(id) }
        processNext()
    }

    func processNext() {
        defer {
            // Preserve an existing background window through the decoder
            // check. If there is no window yet, still request the next one.
            if active || !phoneWork.hasTime || !backlog.contains(where: { audioSignalChecks[$0] != nil }) {
                updateProcessingTime()
            }
        }
        guard processing.isEmpty, active || phoneWork.hasTime, currentID == nil, !busy,
              !blocked, !processingAccessUnavailable, recoveringID == nil, !peer.isReceiving else { return }
        // A Stop can beat the file by minutes. Park only confirmed dual
        // recordings and continue draining unrelated work. The absolute
        // deadline survives relaunch and does not renew on a duplicate Stop.
        watchTransferWake?.cancel()
        watchTransferWake = nil
        var deferred: [UUID] = []
        var earliest: Date?
        defer {
            backlog.append(contentsOf: deferred)
            if active, let earliest {
                let delay = max(0, min(300, earliest.timeIntervalSinceNow))
                watchTransferWake = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard !Task.isCancelled, let self, self.active else { return }
                    self.processNext()
                }
            }
        }
        while let next = backlog.firstIndex(where: {
            audioSignalChecks[$0] == nil &&
                (active ? index.canQueueSavedWork($0, watchSession: otherID) : eligibleOffscreen($0))
        }) {
            let id = backlog.remove(at: next)
            guard var job = meetings.first(where: { $0.id == id }), !job.sample,
                  let work = job.workToResume,
                  (work == .notes && !job.transcript.isEmpty) ||
                    (work != .notes && job.transcript.isEmpty && !job.audioRetired && !job.tracks.isEmpty) else { continue }
            guard let setup = processingSetup, setup.permits(job) else {
                let review: String
                if job.remoteJob?.waitingForReply == true {
                    review = AstraOutput.Failure.interrupted.localizedDescription
                } else if processingSetup == nil {
                    review = work == .notes ? "Choose a notes service in Settings." :
                        ProcessingAccessError.missing.localizedDescription
                } else {
                    review = work == .notes ? "Ready to write notes. Confirm before sharing text." :
                        "Ready to transcribe. Review the recording before sending it."
                }
                job.requireProcessingReview(review, at: .now)
                if !update(job) { return }
                continue
            }
            if let deadline = job.watchTransferDeadline, job.waitingForWatch {
                deferred.append(id)
                earliest = min(earliest ?? deadline, deadline)
                let status = "Waiting for Watch audio. If it’s delayed, WaxJot will use iPhone audio."
                if job.status != status {
                    job.status = status
                    if !update(job) { return }
                }
                continue
            }
            if work != .notes, job.needsSignalCheck {
                deferred.append(id)
                checkAudioSignal(id)
                continue
            }
            // An expired deadline may be the only durable evidence of the
            // handoff after a peer-originated Stop. Keep it through suspension
            // until the Watch replies, the file arrives or the transcript saves.
            if otherID != id || index.pendingStops.contains(id) { job.watchTransferDeadline = nil }
            if setup.remote && job.remoteJob == nil { job.remoteJob = RemoteJob(setup: setup.id, automatic: true) }
            job.pendingWork = work
            job.status = work == .notes ? "Writing notes…" : (job.candidates.count > 1 ? "Comparing microphones…" : "Transcribing…")
            guard update(job) else { return }
            processing[id] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.phoneWork.endRequest()
                    self.processing[id] = nil
                    self.transcriptionProgress[id] = nil
                    // iOS may suspend the foreground expiry timer during
                    // packaging or while a final section is in flight.
                    if !self.active { self.expireAudio() }
                    self.processNext()
                }
                do {
                    _ = try self.requireSetup(setup.id)
                    var words = job.transcript
                    if work != .notes {
                        let selection: (words: [Quote], choice: TrackSelection.Choice)
                        if setup.voice == .offline {
                            selection = try await self.transcribeSource(job)
                        } else {
                            selection = try await self.transcribeWithOpenAI(job, setup: setup)
                        }
                        try Task.checkCancellation()
                        guard var value = self.meetings.first(where: { $0.id == id }),
                              let current = value.workToResume, value.transcript == job.transcript else { return }
                        if setup.voice == .offline && value.shouldRecompare(after: job) {
                            if !self.backlog.contains(id) { self.backlog.insert(id, at: 0) }
                            return
                        }
                        words = selection.words
                        guard TranscriptValidity.hasSpeech(words) else {
                            throw TrackSelection.Failure.unreadable
                        }
                        try value.validateTranscription(from: job, trackID: selection.choice.trackID, library: self.library)
                        value.transcript = words
                        value.transcriptProvider = setup.audioDescription
                        value.sourceTrackID = selection.choice.trackID
                        value.sourceReason = selection.choice.reason
                        if case .wordsOnly = current {
                            value.pendingWork = nil
                            value.status = "Transcript ready. Your notes were kept."
                            self.update(value)
                            return
                        }
                        value.pendingWork = .notes
                        value.status = "Writing notes…"
                        guard self.update(value) else { return }
                    }
                    try Task.checkCancellation()
                    self.phoneWork.endRequest()
                    guard self.active || (self.phoneWork.hasTime && self.eligibleOffscreen(id)) else {
                        throw ProcessingPause()
                    }
                    try self.requireAudioCleanup(for: id)
                    let notes: MeetingNotes
                    if setup.notes == .offline {
                        notes = try await LocalProcessor.summarize(words)
                    } else {
                        notes = try await self.writeWithAstra(id, transcript: words, setup: setup)
                    }
                    try Task.checkCancellation()
                    guard var result = self.meetings.first(where: { $0.id == id }),
                          result.workToResume == .notes else { return }
                    result.pendingWork = nil
                    result.remoteJob = nil
                    if result.notes == job.notes && result.transcript == words {
                        result.notes = notes
                        result.notesProvider = setup.notesDescription
                        result.status = ""
                    } else {
                        result.status = "Your edits were kept. Process again to replace them."
                    }
                    self.update(result)
                } catch is ProcessingPause {
                    // The current section was already saved. Resume at the next
                    // boundary, never by re-sending the previous section.
                    if let job = self.meetings.first(where: { $0.id == id }), job.workToResume != nil,
                       !self.backlog.contains(id) { self.backlog.insert(id, at: 0) }
                } catch {
                    guard !Task.isCancelled, var result = self.meetings.first(where: { $0.id == id }),
                          result.workToResume != nil else { return }
                    let writing = result.workToResume == .notes
                    result.pendingWork = nil
                    result.status = error.localizedDescription
                    if writing && setup.notes != .offline {
                        result.status = "Transcript saved. " + error.localizedDescription
                        result.remoteJob = nil
                    }
                    self.update(result)
                }
            }
            break
        }
    }

    private func transcribeSource(_ meeting: Meeting) async throws -> (words: [Quote], choice: TrackSelection.Choice) {
        var sources = meeting.candidates.map { (track: $0, url: audioURL($0)) }
        var failure: Error?
        while !sources.isEmpty {
            let choice: TrackSelection.Choice
            do {
                choice = try await TrackSelection.recommend(sources)
            } catch {
                try Task.checkCancellation()
                throw failure ?? error
            }
            guard let index = sources.firstIndex(where: { $0.track.id == choice.trackID }),
                  var latest = meetings.first(where: { $0.id == meeting.id }) else { throw CancellationError() }
            let source = sources.remove(at: index)
            let name = source.track.mic.rawValue
            latest.status = "Transcribing \(name) audio…"
            guard update(latest) else { throw CocoaError(.fileWriteUnknown) }
            do {
                transcriptionProgress[meeting.id] = nil
                let words = try await recognize(url: source.url, language: meeting.language, meeting: meeting.id)
                guard TranscriptValidity.hasSpeech(words) else { throw TrackSelection.Failure.unreadable }
                let reason: String
                if failure != nil { reason = "Used \(name) because the other recording couldn’t be transcribed." }
                else if meeting.workToResume?.requestedTrack != nil { reason = "You chose the \(name) recording." }
                else { reason = choice.reason }
                return (words, .init(trackID: choice.trackID, reason: reason))
            } catch {
                try Task.checkCancellation()
                guard !sources.isEmpty else { throw error }
                if (meeting.language == "auto" || meeting.language.hasPrefix("bs")) && !WhisperModelManager.shared.installed {
                    throw error
                }
                failure = error
            }
        }
        throw failure ?? TrackSelection.Failure.unreadable
    }

    func suspendProcessing() {
        for (id, task) in processing {
            task.cancel()
            if !backlog.contains(id) { backlog.insert(id, at: 0) }
        }
    }

    private func recognize(url: URL, language: String, meeting id: UUID) async throws -> [Quote] {
        let progress: WhisperProcessor.Progress = { [weak self] value in
            if self?.processing[id] != nil { self?.transcriptionProgress[id] = value }
        }
        let installed = WhisperModelManager.shared.installed
        if language == "auto" || language.hasPrefix("bs") || (preferWhisper && installed) {
            return try await WhisperProcessor.transcribe(url: url, language: language, progress: progress)
        }
        do {
            return try await LocalProcessor.transcribe(url: url, language: language)
        } catch {
            try Task.checkCancellation()
            guard installed else { throw error }
            return try await WhisperProcessor.transcribe(url: url, language: language, progress: progress)
        }
    }
}
