import Foundation
import Testing
@testable import WaxJotCore

@Suite("iPhone backup Live Activity lifetime")
struct BackupLifetimeTests {
    private let request = Date(timeIntervalSinceReferenceDate: 831_000_000)
    private let instant = ContinuousClock.now

    @Test func admissionCountsStandbyAndRejectsTheExactLimit() {
        let start = request.addingTimeInterval(15 * 60)
        let cutoff = start.addingTimeInterval(7 * 3600 + 45 * 60)
        #expect(BackupLifetime.fits(until: cutoff.addingTimeInterval(-1), from: request))
        #expect(!BackupLifetime.fits(until: cutoff, from: request))
        #expect(!BackupLifetime.fits(until: cutoff.addingTimeInterval(1), from: request))
    }

    @Test func repeatedExtensionsCannotRenewTheActivity() {
        let lifetime = BackupLifetime(requestedAt: request, instant: instant)
        let first = request.addingTimeInterval(7 * 3600 + 35 * 60)
        let extended = first.addingTimeInterval(15 * 60)
        #expect(lifetime.allows(until: extended, at: first.addingTimeInterval(-60),
                                instant: instant.advanced(by: .seconds(7 * 3600 + 34 * 60))))
        let later = extended.addingTimeInterval(-60)
        let clock = instant.advanced(by: .seconds(7 * 3600 + 49 * 60))
        #expect(!lifetime.allows(until: extended.addingTimeInterval(15 * 60), at: later, instant: clock))
        #expect(!lifetime.allows(until: request.addingTimeInterval(8 * 3600), at: later, instant: clock))
        #expect(!lifetime.allows(until: later, at: later, instant: clock))
    }

    @Test func backwardsClockChangeCannotRecoverElapsedTime() {
        let lifetime = BackupLifetime(requestedAt: request, instant: instant)
        // The wall clock reads 7h20m after the request. Only ten real minutes remain.
        let now = request.addingTimeInterval(7 * 3600 + 20 * 60)
        let clock = instant.advanced(by: .seconds(7 * 3600 + 50 * 60))
        #expect(lifetime.allows(until: now.addingTimeInterval(599), at: now, instant: clock))
        #expect(!lifetime.allows(until: now.addingTimeInterval(600), at: now, instant: clock))
        #expect(!lifetime.allows(until: now.addingTimeInterval(900), at: now, instant: clock))
    }
}
