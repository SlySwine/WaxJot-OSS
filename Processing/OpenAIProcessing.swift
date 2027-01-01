import Foundation

/// Captured AAC stays in the protected library. Only the selected microphone
/// and one losslessly repackaged part at a time go to the configured relay.
extension RecorderStore {
    private func approvedMeeting(_ id: UUID, setup: ProcessingSetup) throws -> Meeting {
        _ = try requireSetup(setup.id)
        guard let value = meetings.first(where: { $0.id == id }), !value.sample,
              value.remoteJob?.setup == setup.id, value.workToResume != nil else { throw CancellationError() }
        return value
    }

    /// The foreground timer can be suspended while iOS finishes a request.
    /// Refuse the next section at the deadline even if cleanup cannot commit.
    private func approvedAudio(_ id: UUID, setup: ProcessingSetup) throws -> Meeting {
        let value = try approvedMeeting(id, setup: setup)
        if let deadline = value.audioExpiry, deadline.timeIntervalSinceNow <= 0 {
            expireAudio()
            throw CancellationError()
        }
        guard !value.audioRetired else { throw CancellationError() }
        return value
    }

    private func checkpoint(_ job: RemoteJob, meeting id: UUID, setup: ProcessingSetup,
                            status: String? = nil, count seconds: TimeInterval? = nil) throws {
        var current = try approvedMeeting(id, setup: setup)
        try job.validateSource(in: current, library: library)
        current.remoteJob = job
        if let status { current.status = status }
        guard update(current, countingAudio: seconds) else { throw CocoaError(.fileWriteUnknown) }
    }

    func transcribeWithOpenAI(_ meeting: Meeting, setup: ProcessingSetup) async throws
        -> (words: [Quote], choice: TrackSelection.Choice) {
        let id = meeting.id
        _ = try approvedAudio(id, setup: setup)
        guard var job = meeting.remoteJob, !job.waitingForReply else { throw AstraOutput.Failure.interrupted }
        let client = try relay(setup)
        let choice: TrackSelection.Choice
        if let source = job.source {
            choice = TrackSelection.Choice(trackID: source, reason: "Resumed the selected microphone.")
        } else {
            choice = try await TrackSelection.recommend(meeting.candidates.map { ($0, audioURL($0)) })
        }
        // A resumed checkpoint bypasses comparison. It must pass the same
        // decoded-signal gate as a fresh request on either microphone.
        guard let track = meeting.candidates.first(where: { $0.id == choice.trackID }),
              track.noSignal == false else {
            throw AstraOutput.Failure.changed
        }
        _ = try approvedAudio(id, setup: setup)
        let audio = try await AstraAudio.open(url: audioURL(track), shortSections: setup.voice == .transcribe)
        let latest = try approvedAudio(id, setup: setup)
        guard setup.permits(latest), latest.tracks.contains(track), !latest.audioRetired,
              job.duration == nil || job.duration == audio.duration, job.count == nil || job.count == audio.count,
              (0...audio.count).contains(job.next),
              job.next == 0 || job.nextStart == audio.start(at: job.next) else { throw AstraOutput.Failure.changed }
        try job.bindSource(track, in: latest, library: library)
        job.duration = audio.duration
        job.count = audio.count
        if job.next == audio.count, latest.remoteJob?.sourceSnapshot == nil {
            try checkpoint(job, meeting: id, setup: setup)
        }
        while job.next < audio.count {
            _ = try approvedAudio(id, setup: setup)
            guard active || phoneWork.hasTime else { throw ProcessingPause() }
            let part = try await audio.segment(at: job.next)
            try Task.checkCancellation()
            let live = try approvedAudio(id, setup: setup)
            guard setup.permits(live), live.tracks.contains(track), !live.audioRetired, live.remoteJob?.waitingForReply == false else {
                throw AstraOutput.Failure.changed
            }
            let label = "\(setup.voice.rawValue) · \(track.mic.rawValue) · \(job.next + 1) of \(audio.count)"
            transcriptionProgress[id] = part.start / audio.duration
            if !AstraUsage.current(index.astraUsage).allowsRemaining(audio.duration - part.start,
                    automatic: job.automatic, limit: setup.automaticAstraHours) {
                throw AstraUsage.NeedsReview()
            }
            try protectCloudRequest()
            job.waitingForReply = true
            try checkpoint(job, meeting: id, setup: setup, status: label,
                           count: part.duration)
            let words = try await Self.transcribePart(part, with: client, service: setup.voice,
                                                      expires: live.audioExpiry) { [weak self] usage in
                // A malformed transcript can still reflect a billed request.
                // This replaces no content and grants no permission to retry.
                self?.commit { $0.astraUsage?.observed(input: usage.inputTokens, output: usage.outputTokens) }
            }
            job.words.append(contentsOf: words)
            job.waitingForReply = false
            job.next += 1
            job.nextStart = part.end
            try checkpoint(job, meeting: id, setup: setup)
            transcriptionProgress[id] = part.end / audio.duration
            if job.next < audio.count { phoneWork.endRequest() }
        }
        return (try job.completedTranscript(), choice)
    }

    @concurrent private static func transcribePart(_ part: AstraAudio.Segment,
                                                  with client: AstraTransport, service: VoiceService,
                                                  expires: Date?,
                                                  onUsage: @MainActor @Sendable (AstraTransport.Usage) -> Void) async throws -> [Quote] {
        try Task.checkCancellation()
        let clip = AstraAttachment(mimeType: part.mimeType, data: part.data, expires: expires)
        switch service {
        case .transcribe:
            let text = try await client.transcribe(audio: clip)
            try Task.checkCancellation()
            // File transcription returns text without time alignment. The one
            // reliable timestamp is the actual beginning of this audio section.
            return text.isEmpty ? [] : [Quote(offset: part.start, text: text)]
        case .astra:
            let response = try await client.respondWithUsage(instructions: AstraOutput.listen,
                prompt: AstraOutput.request(part: part.index + 1, duration: part.duration), audio: clip)
            if let usage = response.usage { await onUsage(usage) }
            try Task.checkCancellation()
            return try AstraOutput.transcript(response.text, part: part.index + 1, start: part.start, duration: part.duration)
        case .offline:
            throw ProcessingAccessError.missing
        }
    }

    func writeWithAstra(_ id: UUID, transcript: [Quote], setup: ProcessingSetup) async throws -> MeetingNotes {
        let client = try await textClient(setup)
        let prompt = try await Self.prepareText(transcript, question: nil)
        let latest = try approvedMeeting(id, setup: setup)
        guard var job = latest.remoteJob, !job.waitingForReply, latest.workToResume == .notes,
              latest.transcript == transcript, job.source == nil else { throw AstraOutput.Failure.changed }
        try requireAudioCleanup(for: id)
        try protectCloudRequest()
        job.waitingForReply = true
        try checkpoint(job, meeting: id, setup: setup, status: "\(setup.notesModelName) is writing notes…")
        let answer = try await sendText(prompt, instructions: AstraOutput.summarize, setup: setup, with: client)
        return try await Self.readNotes(answer, transcript: transcript)
    }

    func answerWithAstra(_ question: String, meeting: Meeting, confirmedID: UUID) async throws -> [NoteItem] {
        let setup = try requireSetup(confirmedID)
        let client = try await textClient(setup)
        let prompt = try await Self.prepareText(meeting.transcript, question: question)
        guard !meeting.sample, !meeting.transcript.isEmpty,
              meetings.contains(where: { $0.id == meeting.id && $0.transcript == meeting.transcript })
        else { throw CancellationError() }
        try requireAudioCleanup(for: meeting.id)
        let answer = try await sendText(prompt, instructions: AstraOutput.answer, setup: setup, with: client)
        return try await Self.readAnswers(answer, transcript: meeting.transcript)
    }

    private func sendText(_ prompt: String, instructions: String, setup: ProcessingSetup,
                          with client: AstraTransport) async throws -> String {
        _ = try requireSetup(setup.id)
        do {
            let reply = try await client.respond(instructions: instructions, prompt: prompt, audio: nil)
            _ = try requireSetup(setup.id)
            return reply
        } catch let failure as AstraTransport.Failure {
            if failure.requiresAuthentication, setup.notes == .plan, let account = setup.account {
                // Responses admission can fail even when the OAuth grant is
                // still valid. Pause until the user checks access, never replay.
                ChatGPTAccount.shared.requireAccessCheck(for: account)
                throw ProcessingAccessError.plan
            }
            throw failure
        }
    }

    @concurrent private static func prepareText(_ transcript: [Quote], question: String?) async throws -> String {
        try Task.checkCancellation()
        return try AstraOutput.textPrompt(transcript, question: question)
    }

    @concurrent private static func readNotes(_ reply: String, transcript: [Quote]) async throws -> MeetingNotes {
        try Task.checkCancellation()
        return try AstraOutput.notes(reply, transcript: transcript)
    }

    @concurrent private static func readAnswers(_ reply: String, transcript: [Quote]) async throws -> [NoteItem] {
        try Task.checkCancellation()
        return try AstraOutput.answers(reply, transcript: transcript)
    }
}
