import Foundation
import Testing
@testable import WaxJotCore

@Suite("Calendar notification coverage")
struct CalendarCoverageTests {
    let now = Date(timeIntervalSinceReferenceDate: 832_000_000)

    private func calendar(_ offset: TimeInterval) -> Preset {
        let start = now.addingTimeInterval(offset)
        return Preset(title: "", start: start, end: start.addingTimeInterval(600),
                      revision: now, microphones: .phone, prepareEarly: true, calendarStart: true)
    }

    @Test func defaultWatchBackupWarnsBeforeTheFirstMissingCheckEvenWithNoFutureWake() throws {
        let plans = (1...33).map { day in
            let start = now.addingTimeInterval(86_400 * Double(day))
            return Preset(title: "", start: start, end: start.addingTimeInterval(600),
                          revision: now, microphones: .watch, prepareEarly: true, iPhoneBackup: true)
        }
        func update(_ appointments: [Preset], pending: [ReminderAlert] = []) -> ReminderUpdate {
            let index = LibraryIndex(presets: appointments).scheduled(for: .phone)
            let alerts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
            let notices = ReminderAlert.preparationNotices(appointments, in: index, at: now)
            return ReminderUpdate(alerts: alerts, notices: notices,
                                  pending: pending.map(\.command), delivered: [], now: now)
        }
        let full = update(Array(plans.prefix(32)))
        #expect(full.missing.count == 64 && full.coverageWarning == nil)
        let batch = update(plans.reversed())
        let warning = try #require(batch.coverageWarning)
        #expect(batch.missing.count == 64)
        #expect(batch.missing.filter { $0.command.action == .refreshSchedule } == [warning])
        #expect(warning.command.id == plans[31].id)
        #expect(warning.fire == plans[31].start.addingTimeInterval(8 - 900))
        #expect(warning.command.action.informational)
        var gate = ReminderResponseGate()
        gate.receive(warning.command)
        #expect(gate.take(from: [warning.command.id: warning], active: true, at: warning.fire) == nil)
        let replay = update(plans, pending: batch.missing)
        #expect(replay.removePending.isEmpty && replay.missing.isEmpty)
        var cancelled = plans
        cancelled[0].cancelled = true
        let refill = update(cancelled, pending: batch.missing)
        #expect(refill.coverageWarning == nil)
        #expect(refill.removePending.count == 3 && refill.removePending.contains(warning.identifier))
        #expect(refill.missing.count == 3)
        #expect(Set(refill.missing.map(\.command.id)) == [plans[31].id, plans[32].id])
    }

    @Test func watchOnlyOverflowKeepsOneWarningAndDoesNotReplayItAfterDelivery() throws {
        let plans = (1...65).map { i in
            let start = now.addingTimeInterval(4000 + Double(i) * 10)
            return Preset(title: "", start: start, end: start.addingTimeInterval(9),
                          revision: now, microphones: .watch)
        }
        let index = LibraryIndex(presets: plans).scheduled(for: .watch)
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let batch = ReminderUpdate(alerts: starts, pending: [], delivered: [], now: now)
        let warning = try #require(batch.coverageWarning)
        #expect(warning.command.id == plans[63].id)
        #expect(warning.fire == plans[63].start.addingTimeInterval(3 - 900))
        #expect(batch.missing.count == 64 && batch.missing.contains(warning))
        let pending = batch.missing.filter { $0 != warning }.map(\.command)
        // A wall-clock rollback must not replay a warning already delivered.
        let seen = ReminderUpdate(alerts: starts, pending: pending, delivered: [warning.command], now: now)
        #expect(seen.removeDelivered.isEmpty && seen.missing.isEmpty)
        // At the original deadline all starts have entered the urgent window.
        // Use the free slot for a real start and report the gap in the app.
        let due = ReminderUpdate(alerts: starts, pending: pending, delivered: [warning.command], now: warning.fire)
        #expect(due.missing.map(\.command.id) == [plans[63].id])
        #expect(due.removeDelivered == [warning.identifier])
        #expect(due.foregroundCoverageWarning?.command.id == plans[64].id)
        let cleared = ReminderUpdate(alerts: [:], pending: pending, delivered: [warning.command], now: now)
        #expect(cleared.removeDelivered == [warning.identifier])
    }

    @Test func inFlightNotificationsCannotDisplaceAnExtensionOrAnUrgentCalendarPair() throws {
        let flights = (1...64).map { _ in
            Preset(title: "", start: now.addingTimeInterval(-20), end: now.addingTimeInterval(60),
                   revision: now.addingTimeInterval(-600), microphones: .watch)
        }
        let active = ReminderAlert.reconcile(LibraryIndex(presets: flights), keeping: [:], enabled: true, at: now)
        let pending = active.values.map(\.command)
        let warning = try #require(ReminderAlert(recording: UUID(), end: now.addingTimeInterval(600), now: now))
        let next = calendar(100)
        let index = LibraryIndex(presets: [next, calendar(86_400)])
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
        var alerts = active.merging(starts) { first, _ in first }
        alerts[warning.command.id] = warning
        for slots in [0, 1, 2, 3] {
            let update = ReminderUpdate(alerts: alerts, backupChecks: checks,
                                        pending: Array(pending.dropLast(slots)), delivered: [], now: now)
            #expect(update.removePending.isEmpty)
            #expect(update.missing.count == slots)
            if slots == 2 {
                #expect(update.coverageWarning?.command.id == next.id)
                #expect(update.foregroundCoverageWarning == nil)
            } else {
                #expect(update.coverageWarning == nil)
                #expect(update.foregroundCoverageWarning?.command.action == .refreshSchedule)
            }
            #expect(update.missing.contains(warning) == (slots > 0))
            let pair = update.missing.filter { $0.command.id == next.id && $0.command.action != .refreshSchedule }
            #expect(pair.count == (slots == 3 ? 2 : 0))
        }
    }

    @Test func horizonCannotSeparateATriggerFromItsWarningOrEmptyTheQueue() {
        let edge = calendar(3599)
        // Stress the one-hour cutoff. These unrelated notices sort after
        // the trigger and before its eight-second confirmation deadline.
        let ordinary = (0..<66).map { i in
            let start = now.addingTimeInterval(3601 + Double(i) / 100)
            return Preset(title: "", start: start, end: start.addingTimeInterval(3),
                          revision: now, microphones: .phone)
        }
        let index = LibraryIndex(presets: [edge] + ordinary.reversed())
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
        let plan = ReminderUpdate(alerts: starts, backupChecks: checks, pending: [], delivered: [], now: now)
        let actions = plan.missing.filter { $0.command.id == edge.id }.map(\.command.action)
        #expect(actions == [.calendarStart, .start])
        #expect(plan.missing.count == 64)
        #expect(plan.coverageWarning?.command.id == ordinary[61].id)
        let replay = ReminderUpdate(alerts: starts, backupChecks: checks,
                                    pending: plan.missing.map(\.command), delivered: [], now: now)
        #expect(replay.removePending.isEmpty && replay.missing.isEmpty)
    }

    @Test func pendingLateTriggerStillUsesOneOfThe64SlotsUntilDelivery() throws {
        var due = calendar(-1)
        due.revision = now.addingTimeInterval(-3600)
        let future = (1...33).map { calendar(86_400 * Double($0)) }
        let index = LibraryIndex(presets: [due] + future)
        let starts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
        let late = try #require(checks[due.id])
        let pending = ReminderUpdate(alerts: starts, backupChecks: checks,
                                     pending: [late.command], delivered: [], now: now)
        #expect(pending.removePending.isEmpty)
        #expect(pending.missing.count + 1 <= 64)
        #expect(pending.coverageWarning?.command.id == future[30].id)
        let delivered = ReminderUpdate(alerts: starts, backupChecks: checks,
                                       pending: [], delivered: [late.command], now: now)
        #expect(delivered.missing.count == 64)
        #expect(delivered.coverageWarning?.command.id == future[31].id)
    }

    @Test func coverageTracksTheEarliestOmittedTimeEvenWhenPrioritiesDiffer() throws {
        let backup = Preset(title: "", start: now.addingTimeInterval(1800), end: now.addingTimeInterval(2100),
                            revision: now.addingTimeInterval(-100), microphones: .watch,
                            prepareEarly: true, iPhoneBackup: true)
        let warnings = (1...62).map { i in
            let start = now.addingTimeInterval(2400 + 10 * Double(i))
            return Preset(title: "", start: start, end: start.addingTimeInterval(5),
                          revision: now, microphones: .phone)
        }
        let index = LibraryIndex(presets: [backup, calendar(86_400)] + warnings)
        let failures = [backup.id: backup.revision]
        let alerts = ReminderAlert.reconcile(index, keeping: [:], approvedFailures: failures, enabled: true, at: now)
        let notices = ReminderAlert.preparationNotices([backup], in: index, approvedFailures: failures, at: now)
        var checks = ReminderAlert.backupChecks(for: notices, failureDates: [backup.id: now], at: now)
        let passive = try #require(checks[backup.id])
        checks.merge(ReminderAlert.calendarChecks(in: index, enabled: true, at: now)) { current, _ in current }
        let plan = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                  pending: [passive.command], delivered: [], now: now)
        // All 64 urgent warnings keep priority over the passive check and
        // the coverage notice. Report the earlier unserved check in the app.
        #expect(plan.removePending == [passive.identifier])
        #expect(plan.missing.count == 64)
        #expect(plan.missing.first?.command.action == .prepare)
        #expect(plan.coverageWarning == nil)
        #expect(plan.missing.filter { $0.command.action == .start }.count == 63)
        let initial = try #require(plan.foregroundCoverageWarning)
        #expect(initial.command.id == backup.id)
        #expect(initial.fire == now.addingTimeInterval(2))
        let rescan = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                    pending: plan.missing.map(\.command), delivered: [],
                                    now: now.addingTimeInterval(1))
        #expect(rescan.missing.isEmpty && rescan.removePending.isEmpty)
        #expect(rescan.foregroundCoverageWarning?.accepts(initial.command, at: initial.fire) == true)
    }

    @Test func anEarlierUncoveredActionOfTheSameBookingMovesTheExistingWarning() throws {
        let pairs = (1...31).map { calendar(1800 * Double($0)) }
        let start = now.addingTimeInterval(172_800)
        let target = Preset(title: "", start: start, end: start.addingTimeInterval(300),
                            revision: now, microphones: .phone, prepareEarly: true)
        var index = LibraryIndex(presets: pairs + [target, calendar(259_200)])
        func update(_ old: [ReminderAlert]) -> ReminderUpdate {
            let alerts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
            let notices = ReminderAlert.preparationNotices([target], in: index, at: now)
            let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
            return ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                  pending: old.map(\.command), delivered: [], now: now)
        }
        let original = update([])
        let late = try #require(original.coverageWarning)
        #expect(late.command.id == target.id)
        #expect(late.fire == start.addingTimeInterval(-892))
        // An earlier single now takes the last slot. The same target's
        // preparation notice is uncovered as well as its start warning.
        index.presets.append(Preset(title: "", start: now.addingTimeInterval(86_400),
                                    end: now.addingTimeInterval(87_000), revision: now, microphones: .phone))
        let replacement = update(original.missing)
        let early = try #require(replacement.coverageWarning)
        #expect(early.command.id == target.id)
        #expect(early.fire == start.addingTimeInterval(-4495))
        #expect(replacement.removePending.contains(late.identifier))
        #expect(replacement.missing.contains(early))
        #expect(early.accepts(early.command, at: early.fire))
        #expect(!early.accepts(late.command, at: late.fire))
    }

    @Test func aFittingSingleCannotHideTheFirstUnprotectedPairAndCancellationRefillsIt() {
        let pairs = (1...33).map { calendar(86_400 * Double($0)) }
        let start = now.addingTimeInterval(34 * 86_400)
        let single = Preset(title: "", start: start, end: start.addingTimeInterval(300),
                            revision: now, microphones: .phone)
        var index = LibraryIndex(presets: [single] + pairs.reversed())
        func update(_ pending: [ReminderAlert]) -> ReminderUpdate {
            let alerts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
            let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
            return ReminderUpdate(alerts: alerts, backupChecks: checks,
                                  pending: pending.map(\.command), delivered: [], now: now)
        }
        let initial = update([])
        #expect(initial.missing.count == 64)
        #expect(initial.missing.contains { $0.command.id == single.id })
        #expect(initial.coverageWarning?.command.id == pairs[31].id)
        #expect(initial.coverageWarning?.fire == pairs[31].start.addingTimeInterval(-900))
        var cancelled = pairs[0]
        cancelled.cancelled = true
        cancelled.revision.addTimeInterval(1)
        _ = index.merge(cancelled)
        let refill = update(initial.missing)
        #expect(refill.removePending.count == 3)
        #expect(refill.coverageWarning?.command.id == pairs[32].id)
        let held = initial.missing.filter { !refill.removePending.contains($0.identifier) } + refill.missing
        #expect(held.count == 64)
        #expect(!held.contains { $0.command.id == cancelled.id })
        #expect(held.filter { $0.command.id == pairs[31].id }.map(\.command.action) == [.calendarStart, .start])
        let replay = update(held)
        #expect(replay.missing.isEmpty && replay.removePending.isEmpty)
    }
}
