import Foundation
import Testing
@testable import WaxJotCore

@Suite("Choosing one microphone per meeting")
struct TrackQualityTests {
    private func track(_ mic: Mic, offset: Double = 0) -> RecordingTrack {
        RecordingTrack(id: UUID(), mic: mic, started: Date(timeIntervalSince1970: offset),
                       duration: mic == .phone ? 1 : 10_000, fileName: "test.aac")
    }

    private enum Signal { case voice, constant, clipped, silence, hum, hiss, dc, quiet }
    private func result(_ mic: Mic, _ signals: [Signal], duration: Double = 60,
                        offset: Double = 0, rate: Int = 16_000) throws -> TrackQuality {
        var meter = TrackQuality.Meter()
        for type in signals {
            var seed: UInt32 = 1
            let pcm = (0..<(2 * rate)).map { i -> Float in
                let time = Double(i) / Double(rate)
                let cycle = 2 * Double.pi * 240 * time
                let wave = sin(cycle) + 0.55 * sin(3 * cycle)
                let envelope = max(0, sin(9 * Double.pi * time) + 0.15)
                let sample = wave * envelope
                switch type {
                case .voice: return Float(0.15 * sample)
                case .quiet: return Float(0.003 * sample)
                case .constant: return Float(0.1 * sin(cycle))
                case .clipped: return Float(max(-1, min(1, sample * 5)))
                case .silence: return 0
                case .hum: return Float(0.3 * sin(2 * .pi * 60 * time))
                case .hiss:
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    return Float(seed >> 16) / 65_536 - 0.5
                case .dc: return 0.4
                }
            }
            let valid = pcm.withUnsafeBufferPointer { meter.observe($0, rate: rate) }
            try #require(valid)
        }
        return try #require(meter.result(for: track(mic, offset: offset), duration: duration))
    }

    private func expectWinner(_ winner: TrackQuality, over other: TrackQuality,
                              reason: String? = nil) throws {
        let choice = try #require(TrackQuality.choose([winner, other]))
        #expect(choice.trackID == winner.track.id)
        #expect(choice.reason.contains(winner.track.mic.rawValue))
        if let reason { #expect(choice.reason.contains(reason)) }
        #expect(TrackQuality.choose([other, winner]) == choice)
    }

    @Test func shortSourcesUseAllFramesLongSourcesStayWithinBudget() {
        for rate in [7_350, 16_000, 32_000, 44_100, 96_000] {
            let cap = Int64(rate) * 128
            for count: Int64 in [1, 1_024, cap - 1, cap, cap + 1, 2_304_000_000, Int64.max] {
                let windows = TrackQuality.windows(frames: count, rate: rate)
                #expect(windows.count <= 64)
                #expect(windows.first?.lowerBound == 0)
                #expect(windows.last?.upperBound == count)
                #expect(windows.allSatisfy { !$0.isEmpty && $0.count <= rate * 2 })
                #expect(zip(windows, windows.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
                #expect(windows.reduce(0) { $0 + $1.count } == min(Int(cap), Int(count)))
                #expect(windows == TrackQuality.windows(frames: count, rate: rate))
            }
        }
        #expect(TrackQuality.windows(frames: 0, rate: 32_000).isEmpty)
        #expect(TrackQuality.windows(frames: 9, rate: 0).isEmpty)
    }

    @Test func modulationWinsOverSteadyNoiseAndSilence() throws {
        let watch = try result(.watch, [.voice], duration: 30)
        #expect(watch.voiceEvidence > 0.5)
        for type: Signal in [.silence, .hum, .hiss, .dc, .constant] {
            let phone = try result(.phone, [type], duration: 600)
            #expect(phone.voiceEvidence < 0.15)
            try expectWinner(watch, over: phone, reason: "speech-like")
        }
    }

    @Test func quieterCleanTrackBeatsClippingEvenWithAModerateDurationLoss() throws {
        for rate in [8_000, 16_000, 32_000, 48_000] {
            let clipped = try result(.phone, [.clipped], duration: 61, rate: rate)
            let quiet = try result(.watch, [.quiet], duration: 49, rate: rate)
            #expect(clipped.clipping > 0.1)
            #expect(quiet.clipping == 0)
            try expectWinner(quiet, over: clipped, reason: "less clipping")
        }
    }

    @Test func realDurationAndEstimatedActivityBeatIncorrectMetadata() throws {
        let complete = try result(.phone, [.voice, .voice], duration: 300)
        let partial = try result(.watch, [.voice], duration: 215)
        let dropouts = try result(.watch, [.voice, .silence, .silence], duration: 320)
        try expectWinner(complete, over: partial, reason: "covered more")
        try expectWinner(complete, over: dropouts, reason: "fewer quiet stretches")
    }

    @Test func silencePaddingAloneDoesNotWinATie() throws {
        let concise = try result(.watch, [.voice], duration: 100)
        let padded = try result(.phone, [.voice, .silence], duration: 200)
        try expectWinner(concise, over: padded, reason: "fewer quiet stretches")
    }

    @Test func quietSamplesDoNotBlockTranscription() throws {
        let longer = try result(.watch, [.silence], duration: 7_200)
        let shorter = try result(.phone, [.silence], duration: 7_199)
        try expectWinner(longer, over: shorter, reason: "no clear speech")
        #expect(TrackQuality.choose([longer])?.trackID == longer.track.id)
        #expect(TrackQuality.choose([]) == nil)
    }

    @Test func plausibleStartsBreakTiesButClockSkewDoesNot() throws {
        let earlier = try result(.watch, [.voice], offset: -5)
        let later = try result(.phone, [.voice])
        let same = try result(.watch, [.voice])
        let skewed = try result(.watch, [.voice], offset: -3_600)
        try expectWinner(earlier, over: later, reason: "earlier")
        try expectWinner(later, over: same, reason: "similar")
        try expectWinner(later, over: skewed, reason: "similar")
    }

    @Test func invalidMeasurementsNeverProduceASelection() {
        var meter = TrackQuality.Meter()
        #expect(meter.result(for: track(.phone), duration: 30) == nil)
        let invalid: [Float] = [0, .nan, .infinity]
        let accepted = invalid.withUnsafeBufferPointer { meter.observe($0, rate: 32_000) }
        #expect(!accepted)
        let valid = [Float](repeating: 0.01, count: 640)
        let read = valid.withUnsafeBufferPointer { meter.observe($0, rate: 16_000) }
        #expect(read)
        #expect(meter.result(for: track(.watch), duration: .nan) == nil)
        #expect(meter.result(for: track(.watch), duration: 0) == nil)
    }
}
