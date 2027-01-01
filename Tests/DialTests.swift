import Foundation
import Testing
@testable import WaxJotCore

@Suite("Watch face recording clock")
struct DialTests {
    let start = Date(timeIntervalSinceReferenceDate: 820_000_000)
    var end: Date { start.addingTimeInterval(12) }
    let action = UUID()
    let session = UUID()

    private func scheduled(paused: Bool = false) -> WaxJotDial {
        WaxJotDial(actionID: action, sessionID: session, paused: paused, practice: false,
                  sampled: start.addingTimeInterval(4), elapsed: 4, scheduledEnd: end)
    }

    @Test func legacyScheduledSnapshotCannotCountPastTwelveSecondsOrOfferStart() throws {
        let dial = scheduled()
        let interval = try #require(dial.timerInterval)
        #expect(interval == start...end)
        #expect(!dial.hasElapsed(at: end.addingTimeInterval(-0.01)))
        #expect(dial.faceURL(at: start.addingTimeInterval(8)) == dial.url)
        #expect(dial.url.host == "stop")
        for date in [end, start.addingTimeInterval(56 * 60)] {
            #expect(dial.hasElapsed(at: date))
            #expect(dial.faceURL(at: date) == WaxJotDial.launcher)
        }
        // Presentation changes neither the session nor the original Stop token.
        #expect(dial.recording && dial.sessionID == session && dial.actionID == action)
        let bytes = try JSONEncoder().encode(dial)
        #expect(try JSONDecoder().decode(WaxJotDial.self, from: bytes) == dial)
    }

    @Test func scheduledFaceSwitchesFromStopToItsOwnStartAtDeadline() throws {
        var dial = scheduled()
        dial.afterEndID = UUID()
        let command = try #require(dial.afterEndURL)
        #expect(command.host == "start")
        #expect(command.lastPathComponent != dial.url.lastPathComponent)
        #expect(dial.faceAction(at: end.addingTimeInterval(-0.001)) == .stop(dial.url))
        let bytes = try JSONEncoder().encode(dial)
        let cached = try JSONDecoder().decode(WaxJotDial.self, from: bytes)
        for date in [end, end.addingTimeInterval(90), end.addingTimeInterval(56 * 60)] {
            #expect(cached.faceAction(at: date) == .start(command))
            #expect(cached.faceURL(at: date) == command)
        }
        #expect(cached.sessionID == session && cached.url == dial.url)
    }

    @Test func unsafeDeadlineEntriesRemainOpenOnly() {
        var dial = scheduled()
        dial.afterEndID = action
        #expect(dial.faceAction(at: end) == .check)
        dial.afterEndID = UUID()
        dial.scheduledEnd = start
        #expect(dial.faceAction(at: end) == .check)
        var paused = scheduled(paused: true)
        paused.afterEndID = UUID()
        #expect(paused.faceAction(at: end) == .check)
        let rehearsal = WaxJotDial(actionID: action, sessionID: session, paused: false, practice: true,
                                   sampled: start, elapsed: 0, scheduledEnd: end, afterEndID: UUID())
        #expect(rehearsal.faceAction(at: end) == .check)
    }

    @Test func pausedTimerHasNoRunningIntervalButStillExpires() {
        let dial = scheduled(paused: true)
        #expect(dial.timerInterval == nil)
        #expect(!dial.hasElapsed(at: dial.sampled))
        #expect(dial.faceURL(at: dial.sampled).host == "stop")
        #expect(dial.hasElapsed(at: end))
        #expect(dial.faceURL(at: end) == WaxJotDial.launcher)
        #expect(!dial.matches(session: session, paused: false, practice: false,
                              elapsed: 4, now: dial.sampled, scheduledEnd: end))
    }

    @Test(arguments: [true, false])
    func extensionInvalidatesOldDeadlineEvenWhilePaused(_ paused: Bool) {
        let old = scheduled(paused: paused)
        let later = end.addingTimeInterval(900)
        #expect(old.matches(session: session, paused: paused, practice: false,
                             elapsed: 4, now: old.sampled, scheduledEnd: end))
        #expect(!old.matches(session: session, paused: paused, practice: false,
                              elapsed: 4, now: old.sampled, scheduledEnd: later))
        #expect(!old.matches(session: session, paused: paused, practice: false,
                              elapsed: 4, now: old.sampled))
        var updated = old
        updated.scheduledEnd = later
        #expect(old.faceURL(at: end) == WaxJotDial.launcher)
        #expect(updated.faceURL(at: end) == old.url)
        #expect(updated.faceURL(at: later) == WaxJotDial.launcher)
        #expect(updated.timerInterval?.upperBound == (paused ? nil : later))
    }

    @Test func invalidScheduledBoundsNeverBecomeManualRecordings() {
        for finish in [start.addingTimeInterval(-1), start] {
            var dial = scheduled()
            dial.scheduledEnd = finish
            let before = finish.addingTimeInterval(-1)
            #expect(dial.timerInterval == nil)
            #expect(dial.hasElapsed(at: before))
            #expect(dial.faceURL(at: before) == WaxJotDial.launcher)
        }
    }

    @Test func incompleteScheduledSnapshotCannotStartAnotherRecording() {
        let malformed = WaxJotDial(actionID: action, sessionID: nil, paused: false, practice: false,
                                   sampled: start, elapsed: 0, scheduledEnd: end)
        #expect(malformed.timerInterval == nil)
        #expect(malformed.hasElapsed(at: start))
        #expect(malformed.faceURL(at: start) == WaxJotDial.launcher)
        #expect(!malformed.matches(session: nil, paused: false, practice: false,
                                    elapsed: 0, now: start))
    }

    @Test func legacySnapshotAndManualRecordingHaveNoDeadline() throws {
        let bytes = Data("""
            {"actionID":"\(action)","sessionID":"\(session)","paused":false,"practice":false,
             "sampled":820000004,"elapsed":4}
            """.utf8)
        let dial = try JSONDecoder().decode(WaxJotDial.self, from: bytes)
        let later = start.addingTimeInterval(24 * 3600)
        #expect(dial.scheduledEnd == nil)
        #expect(dial.timerInterval == nil)
        #expect(!dial.hasElapsed(at: later))
        #expect(dial.faceURL(at: later).host == "stop")
        #expect(dial.matches(session: session, paused: false, practice: false,
                             elapsed: 4, now: dial.sampled))
        #expect(!dial.matches(session: session, paused: false, practice: false,
                              elapsed: 4, now: dial.sampled, scheduledEnd: end))
        let idle = WaxJotDial(actionID: action, sessionID: nil, paused: false, practice: false,
                             sampled: later, elapsed: 0)
        #expect(idle.faceURL(at: later).host == "start")
    }
}
