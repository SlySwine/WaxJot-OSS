import Foundation

/// A Live Activity starts when the iPhone requests standby. Pauses and
/// extensions never reset its lifetime, even across device sleep.
struct BackupLifetime: Sendable {
    static let limit: TimeInterval = 8 * 3600
    let requestedAt: Date
    let instant: ContinuousClock.Instant

    static func fits(until end: Date, from request: Date) -> Bool {
        let span = end.timeIntervalSince(request)
        return span > 0 && span < limit
    }

    func allows(until end: Date, at now: Date, instant current: ContinuousClock.Instant) -> Bool {
        // A backwards clock change can make the original wall deadline
        // look farther away than the actual time remaining in ActivityKit.
        guard Self.fits(until: end, from: requestedAt), Self.fits(until: end, from: now) else { return false }
        let elapsed = instant.duration(to: current)
        return elapsed >= .zero && elapsed < .seconds(Self.limit - end.timeIntervalSince(now))
    }
}
