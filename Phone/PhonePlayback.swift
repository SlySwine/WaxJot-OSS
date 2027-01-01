import SwiftUI
import AVFAudio
import Combine

/// Samples short windows across a track to keep memory and work bounded for long meetings.
private enum Waveform {
    static func peaks(at url: URL, count: Int = 100) throws -> [CGFloat] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { file.close() }
        let total = file.length
        guard total > 0, let samples = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            return []
        }

        var levels: [CGFloat] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let start = total * Int64(index) / Int64(count)
            let length = max(1, min(4096, total - start, total / Int64(count)))
            file.framePosition = start
            try file.read(into: samples, frameCount: AVAudioFrameCount(length))
            guard let channel = samples.floatChannelData?.pointee else { return [] }
            let values = UnsafeBufferPointer(start: channel, count: Int(samples.frameLength))
            let peak = values.reduce(Float.zero) { max($0, abs($1)) }
            levels.append(CGFloat(peak.squareRoot()))
        }
        let high = max(0.02, levels.max() ?? 0)
        return levels.map { max(0.08, $0 / high) }
    }
}

@MainActor
final class PhonePlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var playing = false
    @Published private(set) var peaks: [CGFloat] = []
    @Published private(set) var error: String?
    private var audio: AVAudioPlayer?
    private var timer: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    private var usingSession = false
    private weak var recorder: RecorderStore?
    private var retirement: AnyCancellable?
    private var expiresAt: Date?

    // Playback can continue with the screen locked while the library's
    // foreground expiry timer is suspended. Stop at the same deadline.
    private func checkDeadline() -> Bool {
        if let expiresAt, expiresAt.timeIntervalSinceNow <= 0 {
            reset()
            return false
        }
        return true
    }

    func load(_ track: RecordingTrack, meeting id: UUID, store: RecorderStore) {
        reset()
        recorder = store
        func retained(in index: LibraryIndex) -> Meeting? {
            index.meetings.first { $0.id == id && !$0.audioRetired && $0.tracks.contains(track) }
        }
        guard let meeting = retained(in: store.index) else { return }
        expiresAt = meeting.audioExpiry
        guard checkDeadline() else { return }
        // SwiftUI may not render after screen lock. Release the playback
        // descriptor synchronously on retirement, replacement or deletion.
        retirement = store.$index.dropFirst().sink { [weak self] index in
            guard let self else { return }
            guard let row = retained(in: index) else { reset(); return }
            expiresAt = row.audioExpiry
            _ = checkDeadline()
        }
        let url = store.audioURL(track)
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            // AVAudioPlayer estimates variable-rate ADTS length from bytes.
            // Use the recorder or validated packet clock for both display and
            // seeking. Older tracks can lack a duration.
            let seconds = track.duration > 0 ? track.duration : try Capture.usableDuration(url)
            guard seconds > 0, seconds < Double(Int.max) else { throw CaptureError.empty }
            player.delegate = self
            duration = seconds
            audio = player
            waveformTask = Task { [weak self] in
                let job = Task.detached(priority: .utility) { try? Waveform.peaks(at: url) }
                let result = await withTaskCancellationHandler {
                    await job.value
                } onCancel: {
                    job.cancel()
                }
                guard !Task.isCancelled, let self, checkDeadline() else { return }
                peaks = result ?? []
            }
        } catch {
            self.error = "Can’t open this audio file. Try another microphone if available."
        }
    }

    func seek(_ seconds: TimeInterval) {
        guard let audio, seconds.isFinite, checkDeadline() else { return }
        let target = min(duration, max(0, seconds))
        if target == duration { pause() }
        audio.currentTime = target
        position = target
    }

    func play(from offset: TimeInterval) {
        guard audio != nil else { return }
        guard offset >= 0 && offset < duration else {
            pause()
            error = "This timestamp falls outside the recording."
            return
        }
        seek(offset)
        if !playing { toggle() }
    }

    func toggle() {
        guard let audio, checkDeadline() else { return }
        if playing {
            pause()
            return
        }
        // A scheduled recorder may own the app's shared session for some
        // time before the interface switches to active recording controls.
        guard recorder?.armedPreset == nil, recorder?.currentID == nil, recorder?.busy != true else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            usingSession = true
            if position >= duration { seek(0) }
            guard self.audio === audio, checkDeadline() else { return }
            guard audio.play() else {
                error = "Playback couldn’t start."
                pause()
                return
            }
            error = nil
            playing = true
            timer = Task { [weak self, weak audio] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, let audio, self.audio === audio, !Task.isCancelled,
                          self.checkDeadline() else { return }
                    if !audio.isPlaying {
                        if self.duration - self.position <= 0.3 { self.position = self.duration }
                        self.pause()
                        break
                    }
                    self.position = min(self.duration, max(0, audio.currentTime))
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func pause(releaseSession: Bool = true) {
        timer?.cancel()
        timer = nil
        audio?.pause()
        playing = false
        if usingSession && releaseSession && AVAudioSession.sharedInstance().category == .playback {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        usingSession = false
    }

    func reset() {
        retirement?.cancel()
        retirement = nil
        expiresAt = nil
        pause()
        waveformTask?.cancel()
        waveformTask = nil
        audio?.delegate = nil
        audio?.stop()
        audio = nil
        error = nil
        peaks = []
        position = 0
        duration = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self, weak player] in
            guard let self, let player, self.audio === player, playing,
                  !player.isPlaying, checkDeadline() else { return }
            pause()
            position = duration
            if !flag { error = "Playback was interrupted." }
        }
    }
}

struct AudioStrip: View {
    @Environment(\.waxAccent) private var accent
    @ObservedObject var playback: PhonePlayback
    let recording: Bool
    let prepared: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        .font(.title3.bold()).foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(accent, in: Circle())
                }
                .disabled(playback.duration <= 0 || recording)
                .accessibilityLabel(playback.playing ? "Pause playback" : "Play audio")

                VStack(spacing: 2) {
                    scrubber
                    HStack {
                        Text(WaxUI.clock(playback.position))
                        Spacer()
                        Text(WaxUI.clock(playback.duration))
                            .accessibilityIdentifier("memoDuration")
                    }.font(.caption.monospacedDigit())
                }
            }
            if let error = playback.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(accent)
            } else if prepared {
                Text("Playback is paused while the iPhone microphone is ready for a meeting.").font(.footnote)
            } else if recording {
                Text("Playback is available when recording stops.").font(.footnote)
            }
        }
    }

    private var scrubber: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let progress = playback.position / max(playback.duration, 0.001)
            Canvas { context, size in
                let levels = playback.peaks
                if levels.isEmpty {
                    let strip = CGRect(x: 0, y: size.height / 2 - 2, width: size.width, height: 4)
                    context.fill(Path(roundedRect: strip, cornerRadius: 2), with: .color(.gray))
                    let done = CGRect(x: 0, y: strip.minY, width: size.width * progress, height: 4)
                    context.fill(Path(roundedRect: done, cornerRadius: 2), with: .color(accent))
                    return
                }
                let interval = size.width / CGFloat(levels.count)
                for (index, level) in levels.enumerated() {
                    let height = max(3, size.height * level)
                    let bar = CGRect(x: CGFloat(index) * interval, y: (size.height - height) / 2,
                                     width: interval * 0.6, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: 2),
                                 with: .color(bar.midX <= size.width * progress ? accent : .gray))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                playback.seek(playback.duration * value.location.x / max(width, 1))
            })
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityIdentifier("memoPosition")
        .accessibilityLabel("Playback position")
        .accessibilityValue(WaxUI.clock(playback.position))
        .accessibilityAdjustableAction { direction in
            playback.seek(playback.position + (direction == .increment ? 10 : -10))
        }
    }
}
