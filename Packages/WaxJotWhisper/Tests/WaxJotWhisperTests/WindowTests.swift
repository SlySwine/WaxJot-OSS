import AVFAudio
import XCTest
@testable import WaxJotWhisper

final class WindowTests: XCTestCase {
    private let rate = RecordingWindows.rate

    func testQuietBoundaryAndContinuousSpeechFallback() {
        var samples = [Float](repeating: 0.1, count: 30 * rate)
        let overlap = RecordingWindows.boundary(samples)
        XCTAssertEqual(overlap.length, 30 * rate)
        XCTAssertEqual(overlap.overlap, rate)

        let quiet = (26 * rate)..<(27 * rate)
        for index in quiet { samples[index] = 0 }
        let pause = RecordingWindows.boundary(samples)
        XCTAssertTrue(quiet.contains(pause.length))
        XCTAssertEqual(pause.overlap, 0)
    }

    func testDigitalSilenceAndLeadingPause() throws {
        var samples = [Float](repeating: 0, count: 10 * rate)
        XCTAssertTrue(RecordingWindows.Window(start: 2, samples: samples).decoderRanges(automatic: true).isEmpty)
        samples[6 * rate] = 0.0001
        let window = RecordingWindows.Window(start: 2, samples: samples)
        let active = try XCTUnwrap(window.decoderRanges(automatic: true).first)
        XCTAssertEqual(active.lowerBound, 6 * rate - rate / 5)
        XCTAssertEqual(active.upperBound, 6 * rate + rate / 5 + 1)
    }

    func testLanguageDetectionCanRestartAfterPauses() {
        var samples = [Float](repeating: 0.1, count: 19 * rate)
        for second in [5, 12] {
            for i in (second * rate)..<((second + 2) * rate) { samples[i] = 0 }
        }
        let window = RecordingWindows.Window(start: 0, samples: samples)
        XCTAssertEqual(window.decoderRanges(automatic: false).count, 1)
        let parts = window.decoderRanges(automatic: true)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts.last?.lowerBound, 14 * rate - rate / 5)
    }

    func testResampledWindowsCoverFileWithoutSkippingAnyTime() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeSignal(to: file, seconds: 67)
        let reader = try RecordingWindows(url: file)
        var lastEnd: TimeInterval = 0
        var count = 0
        while let window = try reader.next() {
            XCTAssertLessThanOrEqual(window.samples.count, 30 * rate)
            XCTAssertLessThanOrEqual(window.start, lastEnd + 0.001)
            XCTAssertGreaterThanOrEqual(window.start, lastEnd - 1.001)
            XCTAssertGreaterThan(window.end, lastEnd)
            lastEnd = window.end
            count += 1
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(lastEnd, 67, accuracy: 0.01)
    }

    func testCompletedWindowsReplayOnceAndOutOfOrderRecordsAreRejected() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeSignal(to: url, seconds: 67)
        let reader = try RecordingWindows(url: url)
        var records: [WhisperCheckpoint] = []
        while let window = try reader.next() {
            let word = WhisperSegment(start: window.start, end: window.end, text: "Section \(records.count)")
            records.append(WhisperCheckpoint(index: records.count, window: window,
                                             nextFrame: reader.nextFrame, segments: [word]))
        }
        let data = try JSONEncoder().encode(records)
        let saved = try JSONDecoder().decode([WhisperCheckpoint].self, from: data)
        // A fully processed recording should not invoke the native model again.
        let unused = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let result = try await WhisperEngine.transcribe(recording: url, model: unused, language: "auto", resuming: saved)
        XCTAssertEqual(result, records.flatMap(\.segments))
        do {
            _ = try await WhisperEngine.transcribe(recording: url, model: unused, language: "auto",
                                                   resuming: Array(saved.reversed()))
            XCTFail("An out-of-order checkpoint must be rejected")
        } catch is InvalidWhisperCheckpoint {}
    }

    private func writeSignal(to url: URL, seconds: Int) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        let frame = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        frame.frameLength = frame.frameCapacity
        let samples = try XCTUnwrap(frame.floatChannelData?[0])
        for i in 0..<Int(frame.frameLength) { samples[i] = 0.05 * sin(Float(i) * .pi / 24) }
        for _ in 0..<seconds { try output.write(from: frame) }
    }

    func testDeduplicationPreservesLaterRepetitionsAndCorrections() {
        let tail = WhisperSegment(start: 26, end: 30, text: "Još nije odobreno.")
        var items = [tail]
        let overlap = WhisperSegment(start: 29.1, end: 33, text: "Nije odobreno. Čekamo do petka.")
        WhisperEngine.append(overlap, overlappingUntil: 30, to: &items)
        XCTAssertEqual(items.last?.text, "Čekamo do petka.")
        let later = WhisperSegment(start: 40, end: 42, text: "Čekamo do petka.")
        WhisperEngine.append(later, overlappingUntil: 30, to: &items)
        XCTAssertEqual(items.last, later)
        var amounts = [WhisperSegment(start: 26, end: 30, text: "The total is $1,500.")]
        let revised = WhisperSegment(start: 29.5, end: 31, text: "The total is $500.")
        WhisperEngine.append(revised, overlappingUntil: 30, to: &amounts)
        XCTAssertEqual(amounts.count, 2)
        XCTAssertEqual(amounts.last, revised)
    }
}
