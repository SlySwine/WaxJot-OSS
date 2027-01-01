import Foundation

/// Compare recordings of the same meeting. These are acoustic estimates, not
/// recognized words. Nothing here edits, combines or time-shifts the recordings.
struct TrackQuality {
    struct Choice: Equatable, Sendable {
        let trackID: UUID
        let reason: String
    }

    let track: RecordingTrack
    let duration: TimeInterval
    let activity: Double
    let clipping: Double
    let voiceEvidence: Double
    let clarity: Double

    // Duration comes from complete packets, not the wall clock or the file size.
    private var score: Double { duration * activity * voiceEvidence * clarity }

    /// Short recordings use every frame. For longer files, sample both ends
    /// and stagger the interior positions to avoid always hitting periodic gaps.
    static func windows(frames: Int64, rate: Int) -> [Range<Int64>] {
        guard frames > 0, (7_350...96_000).contains(rate) else { return [] }
        let width = Int64(rate) * 2
        let count: Int64 = 64
        if frames <= count * width {
            return stride(from: 0 as Int64, to: frames, by: Int(width)).map {
                $0..<min(frames, $0 + width)
            }
        }
        let step = frames / count
        return (0..<count).map { i in
            if i == 0 { return 0..<width }
            if i == count - 1 { return (frames - width)..<frames }
            let phase = (i * 37) % count
            let start = i * step + (step - width) * phase / count
            return start..<(start + width)
        }
    }

    /// Each call takes one mono window. Only scalar summaries of its 40 ms
    /// blocks survive the call, so memory stays bounded for long meetings.
    struct Meter {
        private struct Block {
            let level: Double
            let clipping: Double
            let band: Double
            let change: Double
        }
        private var blocks: [Block] = []

        mutating func observe(_ pcm: UnsafeBufferPointer<Float>, rate: Int) -> Bool {
            guard (7_350...96_000).contains(rate), !pcm.isEmpty, pcm.count <= rate * 2 else { return false }
            let width = rate / 25
            var previousLevel: Double?
            for start in stride(from: 0, to: pcm.count, by: width) {
                let end = min(start + width, pcm.count)
                let count = Double(end - start)
                var sum = 0.0, square = 0.0, differences = 0.0, clipped = 0.0
                var previous = Double(pcm[start])
                for i in start..<end {
                    let x = Double(pcm[i])
                    guard x.isFinite else { return false }
                    sum += x
                    square += x * x
                    differences += (x - previous) * (x - previous)
                    if abs(x) >= 0.98 { clipped += 1 }
                    previous = x
                }
                // Remove DC. Relative first-difference energy is a rough
                // frequency indicator. Downweight low rumble and broadband hiss.
                let power = max(1e-10, (square - sum * sum / count) / count)
                let level = 10 * log10(power)
                let frequency = sqrt(differences / (power * count)) * Double(rate) / (2 * .pi)
                let upper = min(4_500, Double(rate) * 0.20)
                let band = unit((frequency - 60) / 80) * unit((upper - frequency) / (upper * 0.4))
                let change = min(6, abs(level - (previousLevel ?? level)))
                blocks.append(Block(level: level, clipping: clipped / count, band: band, change: change))
                previousLevel = level
            }
            return true
        }

        func result(for track: RecordingTrack, duration: TimeInterval) -> TrackQuality? {
            guard !blocks.isEmpty, duration.isFinite, duration > 0 else { return nil }
            let levels = blocks.map(\.level).sorted()
            let floor = levels[levels.count / 10]
            // Long periods of digital silence shouldn't cause background hiss
            // elsewhere to pass the activity gate, or hide a few quiet words.
            let audible = levels.drop(while: { $0 < -74 })
            let noise = audible.isEmpty ? floor : audible[audible.startIndex + audible.count / 10]
            let peak = audible.isEmpty ? floor : audible[audible.startIndex + audible.count * 95 / 100]
            let gate = max(-74, min(noise + 6, peak - 16))
            var count = 0.0, clipped = 0.0, band = 0.0, variation = 0.0
            for block in blocks where block.level >= gate {
                count += 1
                clipped += block.clipping
                band += block.band
                variation += block.change
            }
            // Stationary sounds get little weight even when louder than speech.
            let n = max(1, count)
            let activity = count / Double(blocks.count)
            let evidence = band / n * unit(variation / n / 1.5)
            let clipping = clipped / n
            // Modest penalties for weak signals and poor noise separation.
            // Extra gain brings no reward once the recording is loud enough.
            let level = 0.6 + 0.4 * unit((peak + 65) / 30)
            let contrast = 0.5 + 0.5 * unit((peak - floor) / 36)
            let clarity = level * contrast / (1 + 25 * clipping)
            return TrackQuality(track: track, duration: duration, activity: activity,
                                clipping: clipping, voiceEvidence: evidence, clarity: clarity)
        }

        private func unit(_ value: Double) -> Double { min(1, max(0, value)) }
    }

    static func choose(_ readings: [TrackQuality]) -> Choice? {
        guard !readings.isEmpty else { return nil }
        let candidates = readings.filter { $0.voiceEvidence >= 0.15 }
        let bestScore = candidates.map(\.score).max() ?? 0
        // Small score differences can be sampling error. Don't reward long
        // silent padding when a tighter source has as much usable audio.
        var pool = candidates.filter { $0.score >= bestScore * 0.95 }
        let mostActive = pool.map(\.activity).max() ?? 0
        pool = pool.filter { $0.activity >= mostActive * 0.65 }
        if pool.isEmpty { pool = readings }
        let longest = pool.map(\.duration).max() ?? 0
        let tolerance = candidates.isEmpty ? 0 : min(2, longest * 0.01)
        pool = pool.filter { $0.duration >= longest - tolerance }
        let starts = pool.map { $0.track.started }
        guard let first = starts.min(), let last = starts.max() else { return nil }
        let spread = last.timeIntervalSince(first)
        // Different clocks and omitted pauses make timestamps unsuitable for
        // aligning words. A plausible earlier start breaks a close tie only.
        let useStart = spread >= 1 && spread <= min(120, longest * 0.4)
        if useStart { pool = pool.filter { $0.track.started == first } }
        guard let selected = pool.min(by: {
            if $0.track.mic != $1.track.mic { return $0.track.mic == .phone }
            return $0.track.id.uuidString < $1.track.id.uuidString
        }) else { return nil }
        let name = selected.track.mic.rawValue
        let reason: String
        if candidates.isEmpty {
            reason = "\(name) was the longest readable track. The samples showed no clear speech."
        } else if readings.count == 1 {
            reason = "\(name) was the only readable track."
        } else if useStart && pool.count == 1 {
            reason = "\(name) started earlier and the samples were similar."
        } else if pool.count > 1 {
            reason = "The samples were similar. Using \(name)."
        } else if let other = readings.filter({ $0.track.id != selected.track.id }).max(by: { $0.score < $1.score }) {
            if other.clipping > selected.clipping + 0.01 {
                reason = "\(name) had less clipping in the samples."
            } else if selected.activity > other.activity * 1.5 && other.voiceEvidence >= 0.15 {
                reason = "\(name) had fewer quiet stretches in the samples."
            } else if selected.duration > other.duration * 1.05 && other.voiceEvidence >= 0.15 {
                reason = "\(name) covered more of the meeting."
            } else if other.clarity + 0.1 < selected.clarity && other.voiceEvidence >= 0.15 {
                reason = "\(name) had a clearer signal in the samples."
            } else {
                reason = "\(name) had more speech-like audio in the samples."
            }
        } else {
            reason = "Using \(name)."
        }
        return Choice(trackID: selected.track.id, reason: reason)
    }
}
