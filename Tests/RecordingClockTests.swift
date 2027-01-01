import Foundation
import Testing
@testable import WaxJotCore

@Suite("Recording clock and Watch battery")
struct RecordingClockTests {
    @Test func confirmationRemainsFastAndOffscreenChecksAreCoalesced() throws {
        for visible in [false, true] {
            let starting = try #require(RecordingClock.next(active: visible, practice: false, confirmed: false,
                                                           paused: false, remaining: nil))
            #expect(starting.delay == .milliseconds(250))
            #expect(starting.tolerance == .zero)
            let capturing = try #require(RecordingClock.next(active: visible, practice: false, confirmed: true,
                                                            paused: false, remaining: nil))
            #expect(capturing.delay == (visible ? .seconds(1) : .seconds(2)))
            #expect(capturing.tolerance == (visible ? .zero : .milliseconds(150)))
        }
    }

    @Test func pauseAndPracticeDoNotPollWhileTheWatchIsDown() throws {
        for visible in [false, true] {
            for confirmed in [false, true] {
                #expect(RecordingClock.next(active: visible, practice: false, confirmed: confirmed,
                                            paused: true, remaining: nil) == nil)
                for remaining in [60.0, 960.0] {
                    let end = try #require(RecordingClock.next(active: visible, practice: false,
                                                              confirmed: confirmed, paused: true, remaining: remaining))
                    #expect(end.delay == .seconds(remaining))
                    #expect(end.tolerance == .zero)
                }
            }
        }
        #expect(RecordingClock.next(active: false, practice: true, confirmed: false,
                                    paused: false, remaining: nil) == nil)
        #expect(RecordingClock.next(active: true, practice: true, confirmed: false,
                                    paused: false, remaining: nil)?.delay == .seconds(1))
    }

    @Test func noRequestedWakeIncludingTolerancePassesTheScheduledEnd() throws {
        for visible in [false, true] {
            for confirmed in [false, true] {
                for paused in [false, true] {
                    for seconds in [-1.0, 0, 0.03125, 0.125, 0.25, 0.375, 1, 1.5, 2, 2.125, 3, 3.125, 10_800] {
                        let tick = try #require(RecordingClock.next(active: visible, practice: false,
                                                confirmed: confirmed, paused: paused, remaining: seconds))
                        #expect(tick.delay >= .zero)
                        #expect(tick.delay + tick.tolerance <= .seconds(max(0, seconds)))
                        if seconds <= 0.25 { #expect(tick.delay == .seconds(max(0, seconds))) }
                        if seconds <= 3 { #expect(tick.tolerance == .zero) }
                    }
                }
            }
        }
    }

    @Test func lowChargeAdvisoryRequiresARealReadingAndOccursOnce() {
        var charge = RecordingCharge()
        for level: Float in [-1, .nan, .infinity, 0.151, 1] {
            let warned = charge.sample(level: level, unplugged: true)
            #expect(!warned)
        }
        let pluggedIn = charge.sample(level: 0.05, unplugged: false)
        #expect(!pluggedIn)
        #expect(!charge.warned)
        let first = charge.sample(level: 0.15, unplugged: true)
        #expect(first)
        #expect(charge.warned)
        let lower = charge.sample(level: 0.1, unplugged: true)
        let empty = charge.sample(level: 0, unplugged: true)
        #expect(!lower && !empty)
        var fresh = RecordingCharge()
        let nextSession = fresh.sample(level: 0, unplugged: true)
        #expect(nextSession)
    }
}
