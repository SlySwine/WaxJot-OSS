#if !os(watchOS)
import Foundation

enum TranscriptValidity {
    /// Check the complete recording without editing the quotes. A gap can
    /// be useful context, but cannot on its own establish a transcript.
    static func hasSpeech(_ words: [Quote]) -> Bool {
        words.contains { quote in
            let text = quote.text
            let content = text.contains("[")
                ? text.replacingOccurrences(of: #"(?i)\[\s*inaudible\s*\]"#, with: "", options: .regularExpression)
                : text
            return content.contains { $0.isLetter || $0.isNumber }
        }
    }
}

extension RemoteJob.SourceSnapshot {
    fileprivate static func read(_ track: RecordingTrack, in meeting: Meeting,
                                 library: RecordingLibrary) throws -> Self {
        guard !meeting.audioRetired, !meeting.sample, meeting.candidates.contains(track),
              let file = try? IncomingAudio.Identity(library.url(track)), file.length > 0 else {
            throw AstraOutput.Failure.changed
        }
        return Self(meeting: meeting.id, track: track, inode: file.inode,
                    bytes: file.length, modified: file.modified)
    }
}

extension RemoteJob {
    /// Silent or inaudible parts still advance the checkpoint. Wait for
    /// the last one before deciding whether the recording has any words.
    func completedTranscript() throws -> [Quote] {
        guard !waitingForReply, let count, count > 0, next == count else { throw AstraOutput.Failure.changed }
        guard TranscriptValidity.hasSpeech(words) else { throw AstraOutput.Failure.noSpeech }
        return words
    }

    /// Called only after AstraAudio has scanned the whole file and matched
    /// the packet duration, part count and resume boundary of a saved job.
    mutating func bindSource(_ track: RecordingTrack, in meeting: Meeting,
                             library: RecordingLibrary) throws {
        guard meeting.remoteJob?.setup == setup, source == nil || source == track.id,
              canResume(in: meeting, library: library) else { throw AstraOutput.Failure.changed }
        let snapshot = try SourceSnapshot.read(track, in: meeting, library: library)
        guard sourceSnapshot == nil || sourceSnapshot == snapshot else { throw AstraOutput.Failure.changed }
        source = track.id
        sourceSnapshot = snapshot
    }

    /// A confirmed retry may drop stale work. An unattended retry may never
    /// switch to a new file, combine two sources, or resend a paid part.
    func canResume(in meeting: Meeting, library: RecordingLibrary) -> Bool {
        guard let source else {
            return sourceSnapshot == nil && next == 0 && words.isEmpty && nextStart == nil
        }
        guard let track = meeting.candidates.first(where: { $0.id == source }),
              let duration, duration > 0, let count, count > 0, (0...count).contains(next),
              next == 0 ? (nextStart == nil && words.isEmpty) : (nextStart != nil),
              let live = try? SourceSnapshot.read(track, in: meeting, library: library) else { return false }
        if let sourceSnapshot { return sourceSnapshot == live }

        // Older checkpoints predate file identities. Watch durations are
        // measured from the verified ADTS packets, while a phone duration can
        // be the recording clock. The full-file pass still runs for both.
        return track.mic != .watch || track.duration == duration
    }

    /// Check immediately before every POST and again before accepting its
    /// reply. Only the selected microphone matters once a request is sent.
    func validateSource(in meeting: Meeting, library: RecordingLibrary) throws {
        guard meeting.remoteJob?.setup == setup else { throw AstraOutput.Failure.changed }
        if source == nil, sourceSnapshot == nil, meeting.workToResume == .notes { return }
        guard sourceSnapshot != nil, canResume(in: meeting, library: library),
              meeting.remoteJob?.source == nil || meeting.remoteJob?.source == source else {
            throw AstraOutput.Failure.changed
        }
    }
}

/// What the user is agreeing to when they confirm an audio request.
/// A resume can never silently turn into a new, potentially billable upload.
enum AudioRetry: Equatable, Sendable {
    case transcribe
    case resume(UUID)
    case startOver
}

extension Meeting {
    func audioRetry(setup: UUID, using source: UUID? = nil, library: RecordingLibrary) -> AudioRetry {
        guard let job = remoteJob, let saved = job.source else { return .transcribe }
        guard job.setup == setup, source == nil || source == saved,
              let count = job.count, job.next < count || TranscriptValidity.hasSpeech(job.words),
              job.canResume(in: self, library: library) else { return .startOver }
        return .resume(saved)
    }

    /// A verified replacement of the same track may be longer. Stop the
    /// selected cloud source even between parts or after relaunch. Keep the
    /// source ID as a hold against automatic requeue by later peer events.
    mutating func holdChangedSource(_ id: UUID) -> Bool {
        guard let job = remoteJob, !audioRetired, transcript.isEmpty, workToResume != .notes,
              job.source == id || (job.source == nil && job.automatic != true &&
                  candidates.contains(where: { $0.id == id })) else { return false }
        pendingWork = nil
        remoteJob = RemoteJob(setup: job.setup, automatic: job.automatic, source: id,
                              waitingForReply: job.waitingForReply)
        status = job.source == nil
            ? "The Watch recording changed. Review it before processing."
            : "The Watch recording changed. Review it before starting over. Earlier parts may be billed again."
        return true
    }

    /// No suspension between this check and publishing the transcript. The
    /// source may have changed after the last response was checkpointed.
    func validateTranscription(from initial: Meeting, trackID: UUID, library: RecordingLibrary) throws {
        guard id == initial.id, !audioRetired, !sample,
              let original = initial.candidates.first(where: { $0.id == trackID }),
              candidates.contains(original), workToResume != nil,
              remoteJob?.setup == initial.remoteJob?.setup else { throw AstraOutput.Failure.changed }
        // Offline recognition may also be followed by cloud notes. Its job
        // has no audio source because no audio was sent.
        if let job = remoteJob, job.source != nil {
            guard job.source == trackID, !job.waitingForReply, job.count == job.next,
                  job.duration == job.nextStart else { throw AstraOutput.Failure.changed }
            try job.validateSource(in: self, library: library)
        }
    }
}
#endif
