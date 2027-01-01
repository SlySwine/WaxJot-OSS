import Foundation

/// Only the recording watchdog needs to wake with the display off. The
/// recorder also enforces a scheduled end independently of this clock.
struct RecordingClock: Equatable, Sendable {
    let delay: Duration
    let tolerance: Duration

    static func next(active: Bool, practice: Bool, confirmed: Bool, paused: Bool,
                     remaining: TimeInterval?) -> Self? {
        if paused || (practice && !active) {
            // No polling. Resume, Extend, or scene activation replans this wake.
            guard let remaining else { return nil }
            return Self(delay: .seconds(max(0, remaining)), tolerance: .zero)
        }
        let starting = !confirmed && !practice
        let interval: TimeInterval = starting ? 0.25 : (active ? 1 : 2)
        let delay = max(0, min(remaining ?? interval, interval))
        // Never add slack during start confirmation or in the final seconds.
        let coalesce = !active && !starting && (remaining ?? .infinity) > interval + 1
        return Self(delay: .seconds(delay), tolerance: coalesce ? .milliseconds(150) : .zero)
    }
}

/// One advisory per real Watch recording. Unknown and charging readings
/// never imply a low battery. This has no authority to stop the recorder.
struct RecordingCharge: Equatable, Sendable {
    private(set) var warned = false

    mutating func sample(level: Float, unplugged: Bool) -> Bool {
        guard !warned, unplugged, (0...0.15).contains(level) else { return false }
        warned = true
        return true
    }
}
