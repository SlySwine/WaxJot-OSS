import Foundation
import Testing
@testable import WaxJotCore

@Suite("Companion controls across two clocks")
struct PeerControlTests {
    private let now = Date(timeIntervalSinceReferenceDate: 823_456_789)

    @Test func revocationMustWinWhenAPendingTimerWakesUpOverdue() {
        let preset = Preset(title: "Planning", start: now, end: now.addingTimeInterval(600),
                            revision: now.addingTimeInterval(-30), microphones: .both, prepareEarly: true)
        #expect(PeerEvent.stop(preset.id).revokesStandby(preset))
        #expect(PeerEvent.remove(preset.id).revokesStandby(preset))
        #expect(!PeerEvent.stop(UUID()).revokesStandby(preset))
        var edit = preset
        edit.title = "Correction"
        edit.revision = now
        #expect(!PeerEvent.preset(edit).revokesStandby(preset))
        edit.prepareEarly = false
        #expect(PeerEvent.preset(edit).revokesStandby(preset))
        edit.prepareEarly = true
        edit.cancelled = true
        #expect(PeerEvent.preset(edit).revokesStandby(preset))
        edit.revision = now.addingTimeInterval(-45)
        #expect(!PeerEvent.preset(edit).revokesStandby(preset))
        edit.cancelled = false
        edit.revision = now
        edit.start.addTimeInterval(30)
        #expect(PeerEvent.preset(edit).revokesStandby(preset))
    }

    @Test func aRefusalDoesNotDischargeTheScheduledStop() throws {
        let id = UUID()
        var phone = PeerControl()
        phone.coordinatedID = id
        let denied = PeerEvent.state(id, false, terminal: false)
        #expect(!denied.replayable)
        #expect(phone.owesStop(id, other: nil, requested: false))
        #expect(!phone.owesStop(UUID(), other: nil, requested: false))
        #expect(PeerEvent.stop(id).replayable)
        #expect(PeerEvent.state(id, false, terminal: true).replayable)
        #expect(!PeerEvent.state(id, true, now).replayable)
        #expect(!PeerEvent.pause(id, true, now, generation: UUID()).replayable)
        #expect(!PeerEvent.pauseState(id, true).replayable)
        #expect(!PeerEvent.extend(id, now).replayable)
    }

    @Test func replayOfARejectedStartCannotBecomeAnActiveStart() {
        var control = PeerControl()
        let id = UUID()
        #expect(control.claimStart(id, sent: now, now: now) == true)
        #expect(control.claimStart(id, sent: now, now: now.addingTimeInterval(1)) == false)
        #expect(control.claimStart(id, sent: now.addingTimeInterval(-2), now: now) == false)
        #expect(control.claimStart(UUID(), sent: now.addingTimeInterval(-9), now: now) == false)
        #expect(control.claimStart(UUID(), sent: now.addingTimeInterval(4), now: now) == false)
        #expect(!PeerEvent.start(id, now, nil).replayable)
    }

    @Test func agePermissionAndPresetRevisionAreCheckedAgainAtCapture() {
        var control = PeerControl()
        let index = LibraryIndex()
        let id = UUID()
        func allowed(dual: Bool, delay: Double) -> Bool {
            control.acceptsStart(id, sent: now, end: nil, revision: nil,
                                 now: now.addingTimeInterval(delay), index: index, dual: dual)
        }
        #expect(allowed(dual: true, delay: 7.9))
        #expect(!allowed(dual: true, delay: 8.1))
        #expect(!allowed(dual: false, delay: 1))
        control.close(id)
        #expect(!allowed(dual: true, delay: 1))
        var scheduled = LibraryIndex()
        let p = Preset(title: "Test", start: now, end: now.addingTimeInterval(3600),
                       revision: now, microphones: .both)
        _ = scheduled.merge(p)
        #expect(control.acceptsStart(p.id, sent: now, end: p.end, revision: p.revision,
                                    now: now, index: scheduled, dual: false))
        #expect(!control.acceptsStart(p.id, sent: now, end: p.end, revision: p.revision.addingTimeInterval(-1),
                                     now: now, index: scheduled, dual: true))
        scheduled.requestStop(p.id)
        #expect(!control.acceptsStart(p.id, sent: now, end: p.end, revision: p.revision,
                                     now: now, index: scheduled, dual: true))
    }

    @Test func reorderedOrClosedSessionStatusCannotDisplaceNewerStatus() {
        let old = UUID(), current = UUID()
        var state = PeerControl()
        #expect(state.acceptActive(current, sent: now, now: now) == true)
        #expect(state.acceptActive(old, sent: now.addingTimeInterval(-1), now: now) == false)
        #expect(state.acceptActive(old, sent: nil, now: now) == false)
        #expect(state.acceptActive(old, sent: now.addingTimeInterval(4), now: now) == false)
        state.close(current)
        #expect(state.acceptActive(current, sent: now.addingTimeInterval(1), now: now) == false)
        #expect(state.acceptActive(UUID(), sent: now.addingTimeInterval(1), now: now) == true)
    }

    @Test func staleResumeDoesNotUndoAFreshPauseEvenWithClockSkew() throws {
        var phone = PeerPause(), watch = PeerPause()
        let pause = phone.localChange(paused: true, at: now)
        let first = try #require(pause)
        watch.appliedRemoteChange(paused: true, generation: first)
        let oldResume = phone.localChange(paused: false, at: now.addingTimeInterval(2))
        #expect(watch.permitsResume(oldResume, active: true))
        #expect(!watch.permitsResume(oldResume, active: false))
        watch.appliedRemoteChange(paused: false, generation: first)
        #expect(!watch.permitsResume(oldResume, active: true))
        let next = watch.localChange(paused: true, at: now.addingTimeInterval(1))
        let newer = try #require(next)
        #expect(!watch.permitsResume(oldResume, active: true))
        #expect(!watch.permitsResume(nil, active: true))
        #expect(watch.permitsResume(newer, active: true))
    }

    @Test func oldPauseFeedbackCannotSatisfyANewRequest() {
        var control = PeerPause()
        let second = now.addingTimeInterval(1)
        _ = control.localChange(paused: true, at: now)
        _ = control.localChange(paused: false, at: second)
        control.abandonReply(now)
        #expect(control.awaiting == second)
        #expect(control.acceptFeedback(sent: second, response: now, now: second) == false)
        #expect(control.acceptFeedback(sent: now, response: nil, now: second) == false)
        #expect(control.acceptFeedback(sent: second, response: second, now: second) == true)
        #expect(control.awaiting == nil)
        #expect(control.acceptFeedback(sent: second.addingTimeInterval(1), response: now, now: second) == false)
        #expect(control.acceptFeedback(sent: now, response: nil, now: second) == false)
        #expect(control.acceptFeedback(sent: nil, response: nil, now: second) == false)
    }

    private enum Legacy: Codable, Equatable {
        case start(UUID, Date, Date?)
        case state(UUID, Bool, Date?)
        case pause(UUID, Bool, Date)
        case pauseState(UUID, Bool)
        case extend(UUID, Date)
    }

    @Test func compactWireFormatWorksInBothUpgradeDirections() throws {
        let id = UUID()
        let pairs: [(PeerEvent, Legacy)] = [
            (.start(id, now, now, revision: now), .start(id, now, now)),
            (.state(id, false, terminal: true), .state(id, false, nil)),
            (.pause(id, true, now, generation: UUID()), .pause(id, true, now)),
            (.pauseState(id, true, sent: now, response: now), .pauseState(id, true)),
            (.extend(id, now, sent: now), .extend(id, now))
        ]
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        for (event, legacy) in pairs {
            let older = try decoder.decode(Legacy.self, from: encoder.encode(event))
            #expect(older == legacy)
            let newer = try decoder.decode(PeerEvent.self, from: encoder.encode(legacy))
            #expect(newer.replayable == event.replayable)
        }
    }
}
