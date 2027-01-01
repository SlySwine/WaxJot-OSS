import Foundation
import Testing
@testable import WaxJotCore

@Suite("Get ready on the Watch")
struct WatchAlertTests {
    private let now = Date(timeIntervalSinceReferenceDate: 871_000_000)
    private func booking(_ lead: TimeInterval = 86400) -> Preset {
        let start = now.addingTimeInterval(lead)
        return Preset(title: "Meeting", start: start, end: start.addingTimeInterval(600),
                      revision: now, acknowledged: true, microphones: .watch, prepareEarly: true)
    }

    @Test func watchAndPhoneUseOnePromptThatCannotStartOrExtendAudio() throws {
        for backup in [false, true] {
            var plan = booking()
            plan.iPhoneBackup = backup
            let index = LibraryIndex(presets: [plan])
            let notices = ReminderAlert.watchPreparationNotices(in: index, at: now)
            let local = try #require(notices[plan.id])
            #expect(local.fire == plan.start.addingTimeInterval(-300))
            #expect(local.command.action == .prepare && local.command.needs == .watch && local.command.watchLocal)
            #expect(local.command.checkFire == local.fire && local.expires == plan.start)
            #expect(!local.accepts(local.command, at: local.fire.addingTimeInterval(-1)))
            #expect(local.accepts(local.command, at: local.fire))
            #expect(!local.accepts(local.command, at: plan.start))
            var gate = ReminderResponseGate()
            gate.receive(local.command)
            #expect(gate.take(from: notices, active: true, at: local.fire) == nil)
            let phone = ReminderAlert.preparationNotices([plan], in: index.scheduled(for: .phone), at: now)
            let fallback = try #require(phone[plan.id])
            #expect(fallback == local && fallback.identifier == local.identifier)
            #expect(local.accepts(fallback.command, at: fallback.fire))
            #expect(ReminderAlert.backupChecks(for: phone, at: now).isEmpty)
            #expect(ReminderAlert.preparationNotices([plan], in: index, readyWatch: plan, at: local.fire).isEmpty)
        }
    }

    @Test func shortWindowsLeaveTheStartWarningIntact() throws {
        var plan = booking(130)
        plan.prepareEarly = false
        let index = LibraryIndex(presets: [plan])
        let local = try #require(ReminderAlert.watchPreparationNotices(in: index, at: now)[plan.id])
        #expect(local.fire == plan.start.addingTimeInterval(-75))
        #expect(local.fire >= plan.watchStandbyStart)
        let phone = ReminderAlert.preparationNotices([plan], in: index, at: now)
        #expect(phone[plan.id] == local)

        let close = booking(25)
        let soon = LibraryIndex(presets: [close])
        #expect(ReminderAlert.watchPreparationNotices(in: soon, at: now)[close.id]?.fire == now.addingTimeInterval(5))
        let late = booking(18)
        let last = LibraryIndex(presets: [late])
        #expect(ReminderAlert.watchPreparationNotices(in: last, at: now).isEmpty)
        #expect(ReminderAlert.reconcile(last, keeping: [:], enabled: true, at: now)[late.id]?.command.action == .start)
    }

    @Test func preparationOnlyRemovesTheNoticeForThatExactRevision() throws {
        let p = booking()
        let index = LibraryIndex(presets: [p])
        let notices = ReminderAlert.watchPreparationNotices(in: index, at: now)
        let before = try #require(notices[p.id])
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let start = try #require(starts[p.id])
        let prepared = ReminderAlert.watchPreparationNotices(in: index, readyWatch: p, at: now)
        let change = ReminderUpdate(alerts: starts, notices: prepared,
                                    pending: [before.command, start.command], delivered: [before.command], now: now)
        #expect(prepared.isEmpty && change.missing.isEmpty)
        #expect(change.removePending == [before.identifier] && change.removeDelivered == [before.identifier])
        var updated = p
        updated.revision.addTimeInterval(3)
        let edited = ReminderAlert.watchPreparationNotices(in: LibraryIndex(presets: [updated]), readyWatch: p,
                                                           keeping: notices, at: updated.revision)
        let after = try #require(edited[p.id])
        #expect(!after.accepts(before.command, at: after.fire))
        #expect(ReminderAlert.watchPreparationNotices(in: index, confirmedWatch: p.id, at: now).isEmpty)
    }

    @Test func terminalBlockedAndUnrelatedBookingsDoNotPrompt() {
        let p = booking()
        var index = LibraryIndex(presets: [p])
        #expect(ReminderAlert.watchPreparationNotices(in: index, enabled: false, at: now).isEmpty)
        #expect(ReminderAlert.watchPreparationNotices(in: index, at: p.start).isEmpty)
        for edit: (inout LibraryIndex) -> Void in [
            { $0.presets[0].cancelled = true }, { $0.finished.insert(p.id) }, { $0.deleted.insert(p.id) },
            { $0.presets[0].microphones = .phone }, { $0.presets[0].id = WatchIntentWindow.meeting },
            { $0.presets[0].end = p.start }, { $0.requestStop(p.id) },
            { $0.meetings.append(Meeting(id: p.id, title: "", started: p.start, language: "en")) }
        ] {
            index = LibraryIndex(presets: [p])
            edit(&index)
            #expect(ReminderAlert.watchPreparationNotices(in: index, at: now).isEmpty)
        }
    }

    @Test func knownPhoneBackupSuppressesTheWatchButAnUnconfirmedRefusalCanBeRescued() {
        var p = booking(1200)
        p.iPhoneBackup = true
        var index = LibraryIndex(presets: [p])
        let failed = now.addingTimeInterval(40)
        index.applyStandbyReport(.prepared(p.id, p.revision, false, failed, failure: .timerRefused), at: failed)
        #expect(ReminderAlert.watchPreparationNotices(in: index, at: failed)[p.id] != nil)
        #expect(ReminderAlert.watchPreparationNotices(in: index, readyPhone: p, at: failed).isEmpty)
        let phone = ReminderAlert.preparationNotices([p], in: index, approvedFailures: [p.id: p.revision], at: failed)
        #expect(phone[p.id]?.command.needs == .phone)
        #expect(phone[p.id]?.fire == p.start.addingTimeInterval(-600))
        p.iPhoneBackup = false
        p.microphones = .both
        index = LibraryIndex(presets: [p])
        #expect(ReminderAlert.watchPreparationNotices(in: index, readyPhone: p, at: failed)[p.id] != nil)
    }

    @Test func deliveryInsideWindowAndLossOfReadinessDoNotReplayAfterDismissal() throws {
        let p = booking(1200)
        let index = LibraryIndex(presets: [p])
        let late = p.start.addingTimeInterval(-85)
        for lostReady in [false, true] {
            let notices = ReminderAlert.watchPreparationNotices(in: index,
                previouslyReady: lostReady ? [p.id: p.revision] : [:],
                newlyReceived: lostReady ? [] : [p.id], at: late)
            let alert = try #require(notices[p.id])
            #expect(alert.fire == late.addingTimeInterval(5))
            let rescan = ReminderAlert.watchPreparationNotices(in: index, keeping: notices, at: late.addingTimeInterval(2))
            #expect(rescan == notices)
            let time = alert.fire.addingTimeInterval(1)
            let restored = ReminderAlert.watchPreparationNotices(in: index, at: time)
            #expect(restored[p.id]?.accepts(alert.command, at: time) == true)
            #expect(restored[p.id]?.accepts(alert.command, at: late) == false)
            let dismissed = ReminderUpdate(alerts: [:], notices: restored, pending: [], delivered: [], now: time)
            #expect(dismissed.missing.isEmpty)
            let present = ReminderUpdate(alerts: [:], notices: restored, pending: [], delivered: [alert.command], now: time)
            #expect(present.removeDelivered.isEmpty && present.missing.isEmpty)
        }
    }

    @Test func nextMeetingWaitsForThePreviousTimerAndDoesNotInterruptItsRecording() throws {
        let first = booking(800)
        let second = booking(1500)
        let tight = booking(1550)
        let index = LibraryIndex(presets: [second, first])
        let prompts = ReminderAlert.watchPreparationNotices(in: index, readyWatch: first, at: now)
        let later = try #require(prompts[second.id])
        #expect(later.fire == first.end.addingTimeInterval(5))
        #expect(prompts.count == 1)
        let done = ReminderAlert.watchPreparationNotices(in: index, readyWatch: second,
                                                        keeping: prompts, at: first.end)
        #expect(done.isEmpty)
        let busy = LibraryIndex(presets: [first, second, tight])
        #expect(ReminderAlert.watchPreparationNotices(in: busy, at: now)[tight.id] == nil)
    }

    @Test func lateAcknowledgmentNeverReschedulesThePrimaryWatchPrompt() throws {
        // Build 45 acknowledged this early booking less than two seconds
        // before its old iPhone trigger. No trigger may move on receipt.
        var p = booking(423.700)
        p.end = p.start.addingTimeInterval(12)
        p.acknowledged = false
        let unconfirmed = ReminderAlert.preparationNotices([p], in: LibraryIndex(), at: now)
        let first = try #require(unconfirmed[p.id])
        #expect(first.command.watchLocal && first.fire == p.start.addingTimeInterval(-300))
        #expect(first.command.checkFire == first.fire)
        let received = now.addingTimeInterval(27.345)
        p.acknowledged = true
        let watch = ReminderAlert.watchPreparationNotices(in: LibraryIndex(presets: [p]),
                                                         newlyReceived: [p.id], at: received)
        #expect(watch[p.id] == first)
        for offset in [28.247, 30.001, 110.338, 123.705] {
            let check = now.addingTimeInterval(offset)
            let phone = ReminderAlert.preparationNotices([p], in: LibraryIndex(), keeping: unconfirmed, at: check)
            #expect(phone[p.id] == first)
            let update = ReminderUpdate(alerts: [:], notices: phone, pending: [first.command],
                                        delivered: [], now: check)
            #expect(update.removePending.isEmpty && update.missing.isEmpty)
        }
    }

    @Test func aTightSaveSharesTheSameDeadlineEvenAfterTransmission() throws {
        for early in [true, false] {
            for lead in [20.0, 25.0, 35.0, 90.0, 302.0] {
                var p = booking(lead)
                p.prepareEarly = early
                let phone = try #require(ReminderAlert.preparationNotices([p], in: LibraryIndex(), at: now)[p.id])
                let watch = ReminderAlert.watchPreparationNotices(in: LibraryIndex(presets: [p]),
                    newlyReceived: [p.id], at: now.addingTimeInterval(1))
                #expect(watch[p.id] == phone)
                #expect(phone.fire > now && phone.expires.timeIntervalSince(phone.fire) >= 15)
            }
        }
    }

    @Test func rollingWatchQueueProtectsTheMissedStartWithEveryPrompt() throws {
        let plans = (1...42).map { booking(Double($0) * 86400) }
        let index = LibraryIndex(presets: plans)
        let notices = ReminderAlert.watchPreparationNotices(in: index, at: now)
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let update = ReminderUpdate(alerts: starts, notices: notices, pending: [], delivered: [], now: now)
        let coverage = try #require(update.coverageWarning)
        #expect(coverage.command.id == plans[31].id)
        #expect(update.missing.count == 63)
        for plan in plans.prefix(31) {
            let actions = update.missing.filter { $0.command.id == plan.id }.map(\.command.action)
            #expect(actions == [.prepare, .start])
        }
    }
}
