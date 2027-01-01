import Foundation

/// Source-language text. Times are seconds from the beginning of the supplied recording.
public struct WhisperSegment: Codable, Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
}

/// A single completed window. Only its new words are stored, never the underlying audio.
public struct WhisperCheckpoint: Codable, Equatable, Sendable {
    public let index: Int
    let firstFrame: Int
    let nextFrame: Int
    let lastFrame: Int
    let segments: [WhisperSegment]

    public var seconds: TimeInterval { Double(lastFrame) / Double(RecordingWindows.rate) }

    init(index: Int, window: RecordingWindows.Window, nextFrame: Int, segments: [WhisperSegment]) {
        self.index = index
        self.firstFrame = Int((window.start * Double(RecordingWindows.rate)).rounded())
        self.nextFrame = nextFrame
        self.lastFrame = firstFrame + window.samples.count
        self.segments = segments
    }

    func matches(_ window: RecordingWindows.Window, index: Int, nextFrame: Int) -> Bool {
        guard self.index == index, self.nextFrame == nextFrame,
              firstFrame == Int((window.start * Double(RecordingWindows.rate)).rounded()),
              lastFrame == firstFrame + window.samples.count else { return false }
        return segments.allSatisfy {
            $0.start >= window.start && $0.start < window.end && $0.end >= $0.start &&
            $0.end <= window.end + 0.0001 && !$0.text.isEmpty
        }
    }
}

public struct InvalidWhisperCheckpoint: LocalizedError {
    public var errorDescription: String? { "The saved transcription position no longer matches the recording." }
}
