import Foundation
import Testing
@testable import WaxJotCore

@Suite("Scheduled recording reminders")
struct ReminderTests {
    private let start = Date(timeIntervalSinceReferenceDate: 840_000_000)
    private var preset: Preset {
        Preset(title: "Planning", start: start, end: start.addingTimeInterval(3600),
               revision: start.addingTimeInterval(-300))
    }

    private var backup: Preset {
        var p = preset
        p.revision = start.addingTimeInterval(-3 * 86400)
        p.microphones = .watch
        p.prepareEarly = true
        p.iPhoneBackup = true
        return p
    }

    @Test func backupUnknownOrAcknowledgedWatchNeverTriggersThePhone() throws {
        var p = backup
        for received in [true, false] {
            p.acknowledged = received
            let index = LibraryIndex(presets: [p])
            let notices = ReminderAlert.preparationNotices([p], in: index, at: p.revision)
            let warning = try #require(notices[p.id])
            #expect(warning.command.needs == .watch && warning.command.phoneBackup)
            #expect(warning.fire == start.addingTimeInterval(-300))
            #expect(ReminderAlert.backupChecks(for: notices, at: p.revision).isEmpty)
            let active = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: p.revision)
            let alert = try #require(active[p.id])
            #expect(alert.command.action == .checkWatch && alert.command.action.informational)
            #expect(alert.fire == start.addingTimeInterval(8) && alert.expires == p.end)
            for ready in [Mic.watch, .phone] {
                let covered = ReminderAlert.preparationNotices([p], in: index,
                    readyPhone: ready == .phone ? p : nil, readyWatch: ready == .watch ? p : nil,
                    at: start.addingTimeInterval(-1200))
                #expect(covered.isEmpty)
                let update = ReminderUpdate(alerts: active, notices: covered,
                    pending: [alert.command, warning.command], delivered: [], now: p.revision)
                #expect(update.removePending == [warning.identifier] && update.missing.isEmpty)
            }
        }
        p.revision = start.addingTimeInterval(-10)
        #expect(ReminderAlert.preparationNotices([p], in: LibraryIndex(), at: p.revision).isEmpty)
    }

    @Test func backupCheckRequiresCurrentFailureAndKeepsTheWarningUntilReady() throws {
        let p = backup
        let failed = start.addingTimeInterval(-1800)
        let approval = [p.id: p.revision]
        let times = [p.id: failed]
        let index = LibraryIndex(presets: [p])
        let waiting = ReminderAlert.preparationNotices([p], in: index,
            approvedFailures: [p.id: p.revision.addingTimeInterval(-1)], at: failed)
        #expect(waiting[p.id]?.command.needs == .watch)
        #expect(ReminderAlert.backupChecks(for: waiting, failureDates: times, at: failed).isEmpty)
        let notices = ReminderAlert.preparationNotices([p], in: index, approvedFailures: approval, at: failed)
        let warning = try #require(notices[p.id])
        #expect(warning.command.needs == .phone && warning.command.phoneBackup)
        #expect(warning.fire == start.addingTimeInterval(-600))
        let alerts = ReminderAlert.reconcile(index, keeping: [:], approvedFailures: approval, enabled: true, at: failed)
        let fallback = try #require(alerts[p.id])
        #expect(fallback.command.action == .start)
        #expect(ReminderAlert.backupChecks(for: notices, at: failed).isEmpty)
        let checks = ReminderAlert.backupChecks(for: notices, failureDates: times, at: failed)
        let check = try #require(checks[p.id])
        #expect(check.fire == start.addingTimeInterval(-900) && check.command.action == .backupCheck)
        #expect(check.command.action.informational)
        let initial = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                     pending: [], delivered: [], now: failed)
        #expect(initial.missing == [warning, fallback, check])
        let recheck = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                     pending: initial.missing.map(\.command), delivered: [], now: failed)
        #expect(recheck.missing.isEmpty && recheck.removePending.isEmpty)
        for ready in [Mic.phone, .watch] {
            let covered = ReminderAlert.preparationNotices([p], in: index,
                readyPhone: ready == .phone ? p : nil, readyWatch: ready == .watch ? p : nil,
                approvedFailures: approval, at: failed)
            let cleared = ReminderUpdate(alerts: alerts, notices: covered,
                backupChecks: ReminderAlert.backupChecks(for: covered, failureDates: times, at: failed),
                pending: initial.missing.map(\.command), delivered: [], now: failed)
            #expect(cleared.removePending == [warning.identifier, check.identifier])
            #expect(cleared.missing.isEmpty)
        }
    }

    @Test func lateFailureChecksOnceEvenAfterColdBootOrDismissal() throws {
        let p = backup
        let approval = [p.id: p.revision]
        let index = LibraryIndex(presets: [p])
        for lead: TimeInterval in [450, 30, 29] {
            let failed = start.addingTimeInterval(-lead)
            let notices = ReminderAlert.preparationNotices([p], in: index, approvedFailures: approval, at: failed)
            let checks = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: failed], at: failed)
            if lead < 30 {
                #expect(checks.isEmpty)
                continue
            }
            let check = try #require(checks[p.id])
            #expect(check.fire == failed.addingTimeInterval(3))
            let initial = ReminderUpdate(alerts: [:], notices: notices, backupChecks: checks,
                                         pending: [], delivered: [], now: failed)
            let warning = try #require(initial.missing.first)
            #expect(warning.command.action == .prepare && warning.command.needs == .phone)
            #expect(warning.fire > check.fire && start.timeIntervalSince(warning.fire) >= 15)
            #expect(initial.missing == [warning, check])
            let later = warning.fire.addingTimeInterval(1)
            let restored = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: failed], at: later)
            let dismissed = ReminderUpdate(alerts: [:], notices: notices, backupChecks: restored,
                                           pending: [], delivered: [], now: later)
            #expect(dismissed.missing.isEmpty)
            var edited = p
            edited.revision = later
            let changed = ReminderAlert.preparationNotices([edited], in: LibraryIndex(presets: [edited]),
                approvedFailures: approval, at: later)
            #expect(ReminderAlert.backupChecks(for: changed, failureDates: [p.id: failed], at: later).isEmpty)
            let cancelled = ReminderUpdate(alerts: [:], pending: [check.command], delivered: [check.command], now: later)
            #expect(cancelled.removePending == [check.identifier] && cancelled.removeDelivered == [check.identifier])
        }
    }

    @Test func longBackupReservesOnlyInsideTheLiveActivityLifetime() throws {
        let failure = start.addingTimeInterval(-3100)
        for spare: TimeInterval in [1800, 900, 600, 60, 31, 30, 0, -1800] {
            var p = backup
            p.end = start.addingTimeInterval(8 * 3600 - spare)
            var index = LibraryIndex(presets: [p])
            let result = index.applyStandbyReport(.prepared(p.id, p.revision, false, failure,
                failure: .timerRefused), at: failure)
            #expect(result)
            let notices = ReminderAlert.preparationNotices([p], in: index,
                approvedFailures: [p.id: p.revision], at: failure)
            let checks = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: failure], at: failure)
            let plan = ReminderUpdate(alerts: [:], notices: notices, backupChecks: checks,
                                      pending: [], delivered: [], now: failure)
            let warning = try #require(plan.missing.first)
            #expect(warning.command.action == .prepare)
            if spare <= 30 {
                #expect(checks.isEmpty && plan.missing.count == 1)
                #expect(warning.fire == start.addingTimeInterval(-600))
                continue
            }
            let check = try #require(checks[p.id])
            #expect(check.fire == start.addingTimeInterval(-min(spare - 1, 900)))
            #expect(index.nextShortcutBackup(at: check.fire) == p)
            #expect(warning.fire > check.fire && start.timeIntervalSince(warning.fire) >= 15)
            #expect(plan.missing == [warning, check])
            let stable = ReminderUpdate(alerts: [:], notices: notices, backupChecks: checks,
                                        pending: [warning.command, check.command], delivered: [],
                                        now: check.fire.addingTimeInterval(-1))
            #expect(stable.missing.isEmpty && stable.removePending.isEmpty)
            let ready = ReminderAlert.preparationNotices([p], in: index, readyPhone: p,
                approvedFailures: [p.id: p.revision], at: check.fire)
            let cleared = ReminderUpdate(alerts: [:], notices: ready, pending: [warning.command],
                                         delivered: [check.command], now: check.fire)
            #expect(cleared.removePending == [warning.identifier] && cleared.removeDelivered == [check.identifier])
        }
    }

    @Test func lateBackupRetainsOneWarningAfterLostStandbyOrFailedAutomation() throws {
        let p = backup
        let index = LibraryIndex(presets: [p])
        let failed = start.addingTimeInterval(-240)
        let approval = [p.id: p.revision]
        let notices = ReminderAlert.preparationNotices([p], in: index, previouslyReady: approval,
                                                      approvedFailures: approval, at: failed)
        let checks = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: failed], at: failed)
        let check = try #require(checks[p.id])
        let first = ReminderUpdate(alerts: [:], notices: notices, backupChecks: checks,
                                   pending: [], delivered: [], now: failed)
        let warning = try #require(first.missing.first)
        #expect(warning.fire.timeIntervalSince(check.fire) >= 5 && warning.command.needs == .phone)
        let after = check.fire.addingTimeInterval(1)
        let restarted = ReminderAlert.preparationNotices([p], in: index, approvedFailures: approval, at: after)
        let restored = ReminderAlert.backupChecks(for: restarted, failureDates: [p.id: failed], at: after)
        let missed = ReminderUpdate(alerts: [:], notices: restarted, backupChecks: restored,
                                    pending: [], delivered: [check.command], now: after)
        #expect(missed.missing.map(\.fire) == [warning.fire])
        let protected = ReminderUpdate(alerts: [:], notices: restarted, backupChecks: restored,
                                       pending: [warning.command], delivered: [], now: after)
        #expect(protected.missing.isEmpty && protected.removePending.isEmpty)
        let dismissed = ReminderUpdate(alerts: [:], notices: restarted, backupChecks: restored,
                                       pending: [], delivered: [], now: warning.fire.addingTimeInterval(1))
        #expect(dismissed.missing.isEmpty)
    }

    @Test func backupDeadlineChangeKeepsDueWarningAndReplacesOnlyAnOlderAttempt() throws {
        let p = backup
        let index = LibraryIndex(presets: [p])
        let warningTime = p.start.addingTimeInterval(-300)
        let before = ReminderAlert.preparationNotices([p], in: index, at: p.revision)
        let warning = try #require(before[p.id])
        let approved = ReminderAlert.preparationNotices([p], in: index, approvedFailures: [p.id: p.revision],
                                                        at: warningTime)
        let due = ReminderUpdate(alerts: [:], notices: approved, pending: [warning.command], delivered: [],
                                 now: warningTime)
        #expect(due.removePending.isEmpty && due.missing.isEmpty)
        #expect(approved[p.id]?.accepts(warning.command, at: warningTime) == true)
        let earlier = start.addingTimeInterval(-1800)
        let old = try #require(ReminderAlert.backupChecks(for: approved, failureDates: [p.id: earlier],
                                                         at: earlier)[p.id])
        let current = ReminderAlert.backupChecks(for: approved, failureDates: [p.id: warningTime], at: warningTime)
        let update = ReminderUpdate(alerts: [:], notices: approved, backupChecks: current, pending: [],
                                    delivered: [old.command, warning.command], now: warningTime)
        #expect(update.removeDelivered == [old.identifier])
        #expect(update.missing.first?.fire == warningTime.addingTimeInterval(3))
        #expect(update.missing.count == 1)
    }

    @Test func foregroundBackupOpenCanRetryOnlyThisFailureBeforeTheDeadline() throws {
        let p = backup
        let failed = start.addingTimeInterval(-720)
        var index = LibraryIndex(presets: [p])
        #expect(!p.phoneBackupMayRetry(at: failed, in: index))
        let reported = index.applyStandbyReport(.prepared(p.id, p.revision, false, failed,
                                                          failure: .timerRefused), at: failed)
        #expect(reported)
        let tapped = start.addingTimeInterval(-590)
        #expect(p.phoneBackupMayRetry(at: tapped, in: index))
        #expect(!p.phoneBackupMayRetry(at: failed.addingTimeInterval(-1), in: index))
        #expect(!p.phoneBackupMayRetry(at: start, in: index))
        var edited = index
        edited.presets[0].revision = tapped
        #expect(!p.phoneBackupMayRetry(at: tapped, in: edited))
        let ready = index.applyStandbyReport(.prepared(p.id, p.revision, true, tapped), at: tapped)
        #expect(ready)
        #expect(!p.phoneBackupMayRetry(at: tapped, in: index))
        for target in [ScheduledMics.phone, .both] {
            var ordinary = p
            ordinary.microphones = target
            ordinary.iPhoneBackup = nil
            #expect(!ordinary.phoneBackupMayRetry(at: tapped, in: LibraryIndex(presets: [ordinary])))
        }
    }

    @Test func consecutiveMeetingChecksOnlyAfterTheEarlierPhoneRecorderIsFree() throws {
        let p = backup
        let failed = start.addingTimeInterval(-2400)
        var first = Preset(title: "Earlier", start: start.addingTimeInterval(-2100),
                           end: start.addingTimeInterval(-300), microphones: .phone)
        var index = LibraryIndex(presets: [first, p])
        let result = index.applyStandbyReport(.prepared(p.id, p.revision, false, failed,
                                                        failure: .timerRefused), at: failed)
        #expect(result)
        func update(_ index: LibraryIndex, at now: Date, queued: [ReminderAlert.Command] = []) -> ReminderUpdate {
            let notices = ReminderAlert.preparationNotices([p], in: index,
                approvedFailures: [p.id: p.revision], at: now)
            let checks = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: failed], at: now)
            return ReminderUpdate(alerts: [:], notices: notices, backupChecks: checks,
                                  pending: queued, delivered: [], now: now)
        }
        let requests = update(index, at: failed).missing
        let trigger = try #require(requests.first { $0.command.action == .backupCheck })
        let warning = try #require(requests.first { $0.command.action == .prepare })
        #expect(trigger.fire == first.end.addingTimeInterval(5))
        #expect(warning.fire > trigger.fire)
        #expect(index.nextShortcutBackup(at: trigger.fire)?.id == p.id)
        // Rebuilding the schedule as the first recorder stops must not
        // discard the still-pending check or shift its delivery.
        var finished = index
        finished.finished.insert(first.id)
        for closure in [first.end.addingTimeInterval(-120), first.end.addingTimeInterval(-0.25),
                        first.end, first.end.addingTimeInterval(1)] {
            let restored = update(finished, at: closure, queued: requests.map(\.command))
            #expect(restored.removePending.isEmpty && restored.missing.isEmpty)
        }
        let released = ReminderAlert.preparationNotices([p], in: finished,
            approvedFailures: [p.id: p.revision], at: first.end)
        let earlier = try #require(ReminderAlert.backupChecks(for: released, failureDates: [p.id: failed],
                                                              at: first.end)[p.id])
        #expect(!earlier.accepts(trigger.command, at: first.end))
        #expect(earlier.accepts(trigger.command, at: trigger.fire))
        let stale = ReminderAlert.Command(id: p.id, action: .backupCheck,
                                          revision: p.revision.addingTimeInterval(-1), checkFire: trigger.fire)
        #expect(!earlier.accepts(stale, at: trigger.fire))
        for target in [ScheduledMics.watch, .both, .phone] {
            first.microphones = target
            first.cancelled = target == .phone
            index.presets = [first, p]
            let next = try #require(update(index, at: failed).missing.first { $0.command.action == .backupCheck })
            #expect(next.fire == (target == .both ? first.end.addingTimeInterval(5) : start.addingTimeInterval(-900)))
        }
        first.cancelled = false
        first.end = start.addingTimeInterval(-25)
        index.presets = [first, p]
        #expect(update(index, at: failed).missing.map(\.command.action) == [.prepare])
    }

    @Test func delayedRecoveryWithdrawsPhoneAdviceWhileTheRealWarningIsStillPending() throws {
        var p = backup
        p.end = start.addingTimeInterval(7 * 3600 + 57 * 60)
        let failed = start.addingTimeInterval(-3000)
        let index = LibraryIndex(presets: [p])
        let first = ReminderAlert.preparationNotices([p], in: index,
            approvedFailures: [p.id: p.revision], at: failed)
        let checks = ReminderAlert.backupChecks(for: first, failureDates: [p.id: failed], at: failed)
        let pending = ReminderUpdate(alerts: [:], notices: first, backupChecks: checks,
                                     pending: [], delivered: [], now: failed).missing
        let old = try #require(pending.first { $0.command.action == .prepare })
        let withdrawn = start.addingTimeInterval(-220)
        #expect(old.command.needs == .phone && old.fire > withdrawn)
        let recovered = ReminderAlert.preparationNotices([p], in: index, keeping: first, at: withdrawn)
        let update = ReminderUpdate(alerts: [:], notices: recovered,
            pending: pending.map(\.command), delivered: [], now: withdrawn)
        #expect(Set(update.removePending) == Set(pending.map(\.identifier)))
        let replacement = try #require(update.missing.first)
        #expect(update.missing.count == 1 && replacement.command.needs == .watch)
        #expect(replacement.fire == withdrawn.addingTimeInterval(5))
        #expect(!replacement.accepts(old.command, at: old.fire))
        let later = withdrawn.addingTimeInterval(1)
        let rescanned = ReminderAlert.preparationNotices([p], in: index, keeping: recovered, at: later)
        #expect(rescanned == recovered)
        let retry = ReminderUpdate(alerts: [:], notices: rescanned,
                                   pending: [replacement.command], delivered: [], now: later)
        #expect(retry.removePending.isEmpty && retry.missing.isEmpty)
        let alreadySeen = ReminderUpdate(alerts: [:], notices: rescanned, pending: [],
                                         delivered: [old.command], now: later)
        #expect(alreadySeen.removeDelivered == [old.identifier] && alreadySeen.missing.isEmpty)
        let ready = ReminderAlert.preparationNotices([p], in: index, readyWatch: p, keeping: recovered, at: later)
        #expect(ready.isEmpty)
    }

    @Test func backupChecksYieldToUpcomingWarningsWhenQueueIsFull() throws {
        let p = backup
        let now = start.addingTimeInterval(-1800)
        let notice = ReminderAlert.preparationNotices([p], in: LibraryIndex(presets: [p]),
            approvedFailures: [p.id: p.revision], at: now)
        let checks = ReminderAlert.backupChecks(for: notice, failureDates: [p.id: now], at: now)
        let check = try #require(checks[p.id])
        let ordinary = (1...64).map { n in
            Preset(title: "", start: start.addingTimeInterval(Double(n)), end: p.end)
        }
        let alerts = ReminderAlert.reconcile(LibraryIndex(presets: ordinary), keeping: [:], enabled: true, at: now)
        let plan = ReminderUpdate(alerts: alerts, notices: notice, backupChecks: checks,
                                  pending: [check.command], delivered: [], now: now)
        #expect(plan.removePending == [check.identifier])
        #expect(plan.missing.count == 64 && plan.missing.first?.command.action == .prepare)
        #expect(!plan.missing.contains { $0.command.action == .backupCheck || $0.command.id == ordinary.last?.id })
    }

    @Test func laterDaysCannotDisplaceAnApprovedBackupForTheCurrentMeeting() throws {
        let p = backup
        let now = start.addingTimeInterval(-1800)
        let later = (1...40).map { day in
            Preset(title: "Follow-up", start: start.addingTimeInterval(Double(day) * 86_400),
                   end: p.end.addingTimeInterval(Double(day) * 86_400), revision: p.revision,
                   microphones: .watch, prepareEarly: true, iPhoneBackup: true)
        }
        let index = LibraryIndex(presets: [p] + later)
        let failures = [p.id: p.revision]
        let notices = ReminderAlert.preparationNotices(index.presets, in: index,
            approvedFailures: failures, at: now)
        let alerts = ReminderAlert.reconcile(index, keeping: [:], approvedFailures: failures,
                                             enabled: true, at: now)
        let checks = ReminderAlert.backupChecks(for: notices, failureDates: [p.id: now], at: now)
        let previous = ReminderUpdate(alerts: alerts, notices: notices, pending: [], delivered: [], now: now)
        let updated = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                     pending: previous.missing.map(\.command), delivered: [], now: now)
        let check = try #require(checks[p.id])
        let before = try #require(previous.coverageWarning)
        let after = try #require(updated.coverageWarning)
        #expect(before.command != after.command)
        #expect(updated.missing == [check, after])
        #expect(updated.removePending.count == 2 && updated.removePending.contains(before.identifier))
        let queued = previous.missing.filter { !updated.removePending.contains($0.identifier) } + updated.missing
        #expect(queued.count == 64)
        #expect(Set(queued.filter { $0.command.id == p.id }.map(\.command.action)) == [.backupCheck, .prepare, .start])
        let replay = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: checks,
                                    pending: queued.map(\.command), delivered: [], now: now.addingTimeInterval(1))
        #expect(replay.missing.isEmpty && replay.removePending.isEmpty)
    }

    @Test func currentBackupCheckTakesTheLastFreeSlotBeforeFutureCoverage() throws {
        let p = backup
        let now = start.addingTimeInterval(-1800)
        let notice = ReminderAlert.preparationNotices([p], in: LibraryIndex(presets: [p]),
            approvedFailures: [p.id: p.revision], at: now)
        let checks = ReminderAlert.backupChecks(for: notice, failureDates: [p.id: now], at: now)
        let check = try #require(checks[p.id])
        let flights = (1...63).map { _ in
            Preset(title: "", start: now.addingTimeInterval(-10), end: now.addingTimeInterval(60),
                   revision: now.addingTimeInterval(-900), microphones: .watch)
        }
        let later = Preset(title: "", start: start.addingTimeInterval(86_400),
                           end: p.end.addingTimeInterval(86_400), revision: now, microphones: .watch)
        let busy = ReminderAlert.reconcile(LibraryIndex(presets: flights), keeping: [:], enabled: true, at: now)
        var alerts = busy
        alerts[later.id] = ReminderAlert(preset: later)
        let plan = ReminderUpdate(alerts: alerts, backupChecks: checks,
                                  pending: busy.values.map(\.command), delivered: [], now: now)
        #expect(plan.removePending.isEmpty && plan.coverageWarning == nil)
        #expect(plan.missing == [check])
    }

    @Test func watchPreparationIsAnInformationalReminderInsideTheStandbyWindow() throws {
        var p = preset
        for target in [ScheduledMics.watch, .both] {
            p.microphones = target
            let prep = try #require(ReminderAlert(preparing: p))
            let fallback = try #require(ReminderAlert(preset: p))
            #expect(prep.command.action == .prepare)
            #expect(prep.identifier != fallback.identifier)
            #expect(prep.fire == start.addingTimeInterval(-75))
            #expect(prep.fire > p.watchStandbyStart)
            #expect(prep.expires == start)
            #expect(!prep.accepts(prep.command, at: start))
            var gate = ReminderResponseGate()
            gate.receive(prep.command)
            #expect(gate.take(from: [p.id: prep], active: true, at: prep.fire) == nil)
        }
        p.microphones = .phone
        #expect(ReminderAlert(preparing: p) == nil)
    }

    @Test func earlyPreparationHasOneFixedTimeAndCannotStartEitherMicrophone() throws {
        var p = preset
        p.prepareEarly = true
        p.revision = start.addingTimeInterval(-3 * 86400)
        for target in ScheduledMics.allCases {
            p.microphones = target
            let prep = try #require(ReminderAlert(preparing: p))
            #expect(prep.command.needs == target)
            let expectedLead: TimeInterval = target == .phone ? 3595 : 600
            #expect(prep.fire == start.addingTimeInterval(-expectedLead))
            #expect(prep.expires == start)
            var gate = ReminderResponseGate()
            gate.receive(prep.command)
            #expect(gate.take(from: [p.id: prep], active: true, at: prep.fire) == nil)
        }
        p.reserveOnSave = true
        for target in ScheduledMics.allCases {
            p.microphones = target
            #expect(ReminderAlert(preparing: p)?.fire == p.revision.addingTimeInterval(5))
        }
        p.microphones = .phone
        p.reserveOnSave = nil
        p.revision = start.addingTimeInterval(-40)
        #expect(ReminderAlert(preparing: p)?.fire == p.revision.addingTimeInterval(5))
        p.revision = start.addingTimeInterval(-19)
        #expect(ReminderAlert(preparing: p) == nil)
        #expect(ReminderAlert(preset: p)?.command.action == .start)
    }

    @Test func preparationNarrowsToMissingDevicesWithoutDuplicatingOrConsumingFallback() throws {
        var p = preset
        p.microphones = .both
        p.prepareEarly = true
        p.acknowledged = true
        let now = p.revision
        let index = LibraryIndex(presets: [p])
        let active = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let fallback = try #require(active[p.id])
        let both = try #require(ReminderAlert.preparationNotices([p], in: index, at: now)[p.id])
        #expect(both.command.needs == .both)
        let phone = try #require(ReminderAlert.preparationNotices([p], in: index, readyWatch: p, at: now)[p.id])
        #expect(phone.command.needs == .phone)
        let watch = try #require(ReminderAlert.preparationNotices([p], in: index, readyPhone: p, at: now)[p.id])
        #expect(watch.command.needs == .watch)
        #expect(phone.identifier == watch.identifier && phone.identifier == both.identifier)
        #expect(!phone.accepts(both.command, at: phone.fire))
        let replaced = ReminderUpdate(alerts: active, notices: [p.id: phone],
                                     pending: [fallback.command, both.command], delivered: [], now: now)
        #expect(replaced.removePending == [both.identifier])
        #expect(replaced.missing == [phone])
        let ready = ReminderAlert.preparationNotices([p], in: index, readyPhone: p, readyWatch: p, at: now)
        #expect(ready.isEmpty)
        let cleared = ReminderUpdate(alerts: active, notices: ready,
                                     pending: [fallback.command, phone.command], delivered: [phone.command], now: now)
        #expect(cleared.removePending == [phone.identifier])
        #expect(cleared.removeDelivered == [phone.identifier])
        #expect(cleared.missing.isEmpty)
        let after = ReminderUpdate(alerts: active, notices: [p.id: watch], pending: [fallback.command],
                                   delivered: [both.command], now: both.fire.addingTimeInterval(1))
        #expect(after.removeDelivered == [both.identifier])
        #expect(after.missing.isEmpty)
    }

    @Test func upgradeReplacesPendingWatchNoticeWithoutRepeatingAnAlreadyDeliveredWarning() throws {
        var p = preset
        p.prepareEarly = true
        p.revision = start.addingTimeInterval(-86400)
        let current = try #require(ReminderAlert(preparing: p))
        let old = ReminderAlert.Command(id: p.id, action: .prepare, revision: p.revision, needs: .watch)
        let pending = ReminderUpdate(alerts: [:], notices: [p.id: current], pending: [old],
                                    delivered: [], now: p.revision)
        #expect(pending.removePending == [current.identifier])
        #expect(pending.missing == [current])
        let seen = ReminderUpdate(alerts: [:], notices: [p.id: current], pending: [],
                                 delivered: [old], now: start.addingTimeInterval(-1800))
        #expect(seen.missing.isEmpty)
        let ready = ReminderUpdate(alerts: [:], notices: [:], pending: [],
                                  delivered: [old], now: start.addingTimeInterval(-1800))
        #expect(ready.removeDelivered == [current.identifier])
    }

    @Test func phonePreparationHonorsOnlyTheMatchingRevisionAndClearsOnTerminalState() throws {
        var p = preset
        p.microphones = .phone
        p.prepareEarly = true
        var stale = p
        stale.revision.addTimeInterval(-1)
        var index = LibraryIndex(presets: [p])
        let now = p.revision
        let previous = try #require(ReminderAlert(preparing: stale))
        let notices = ReminderAlert.preparationNotices([p], in: index, readyPhone: stale, at: now)
        let current = try #require(notices[p.id])
        #expect(current.command.needs == .phone)
        #expect(!current.accepts(previous.command, at: current.fire))
        #expect(ReminderAlert.preparationNotices([p], in: index, readyPhone: p, at: now).isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, at: start).isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, enabled: false, at: now).isEmpty)
        index.finished.insert(p.id)
        #expect(ReminderAlert.preparationNotices([p], in: index, at: now).isEmpty)
        index.finished.remove(p.id)
        index.deleted.insert(p.id)
        #expect(ReminderAlert.preparationNotices([p], in: index, at: now).isEmpty)
        index.deleted.remove(p.id)
        p.cancelled = true
        #expect(ReminderAlert.preparationNotices([p], in: index, at: now).isEmpty)
    }

    @Test func nearTermSaveLeavesTimeToPrepareWithoutRearmingTheNoticeOnRefresh() throws {
        var p = preset
        p.revision = start.addingTimeInterval(-45)
        let index = LibraryIndex()
        let notices = ReminderAlert.preparationNotices([p], in: index, at: p.revision)
        let prep = try #require(notices[p.id])
        #expect(prep.fire == p.revision.addingTimeInterval(5))
        #expect(prep.command.action == .prepare)
        let restored = ReminderAlert.preparationNotices([p], in: index, at: prep.fire.addingTimeInterval(2))
        #expect(restored == notices)
        let dismissed = ReminderUpdate(alerts: [:], notices: restored, pending: [], delivered: [], now: prep.fire.addingTimeInterval(2))
        #expect(dismissed.missing.isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, at: start).isEmpty)
    }

    @Test func directTimerChoiceOnlyExtendsWithConsentAndNeverArmsTheWatch() throws {
        for hours in [0.5, 1, 12, 72] {
            let now = start.addingTimeInterval(-3600 * hours)
            var p = backup
            p.revision = now
            let unchanged = p
            p.choosePhoneTimer(at: now, allowingLongWait: false)
            if hours > 1 {
                #expect(p == unchanged)
                p.choosePhoneTimer(at: now, allowingLongWait: true)
            }
            #expect(p.target == .phone && p.iPhoneBackup == nil && !p.usesPhoneBackup)
            #expect(p.reserveOnSave == (hours > 1 ? true : nil))
            #expect(p.start == unchanged.start && p.end == unchanged.end && p.id == unchanged.id)
            let index = LibraryIndex(presets: [p])
            #expect(p.mayPrepare(on: .phone, at: now, in: index))
            #expect(!p.watchMayPrepare(at: now, in: index))
            #expect(index.nextShortcutBackup(at: now) == nil)
            #expect(!p.mayPrepare(on: .phone, at: p.end, in: index))
        }
    }

    @Test func phoneTimerLossRestoresOneAdvanceWarningWithoutMovingItOnRefresh() throws {
        for reserveNow in [false, true] {
            var p = preset
            p.microphones = .phone
            p.prepareEarly = true
            p.reserveOnSave = reserveNow ? true : nil
            p.revision = start.addingTimeInterval(-43200)
            let now = start.addingTimeInterval(reserveNow ? -21600 : -600)
            let index = LibraryIndex(presets: [p])
            #expect(ReminderAlert.preparationNotices([p], in: index, readyPhone: p, at: now).isEmpty)
            let lost = ReminderAlert.preparationNotices([p], in: index, previouslyReady: [p.id: p.revision], at: now)
            let alert = try #require(lost[p.id])
            #expect(alert.command.needs == .phone && !alert.command.phoneBackup)
            #expect(alert.fire == now.addingTimeInterval(5))
            #expect(ReminderUpdate(alerts: [:], notices: lost, pending: [], delivered: [], now: now).missing == [alert])
            let rescan = ReminderAlert.preparationNotices([p], in: index, keeping: lost, at: now.addingTimeInterval(2))
            #expect(rescan == lost)
            #expect(ReminderAlert.preparationNotices([p], in: index, readyPhone: p, keeping: lost, at: now).isEmpty)
            #expect(ReminderUpdate(alerts: [:], notices: rescan, pending: [], delivered: [],
                                   now: now.addingTimeInterval(7)).missing.isEmpty)
            #expect(ReminderAlert.backupChecks(for: rescan, failureDates: [p.id: now], at: now).isEmpty)
        }
    }

    @Test func nearTermWatchFallbackAllowsSyncTimeAndStillLeavesTimeToAct() throws {
        var p = preset
        p.prepareEarly = true
        for target in [ScheduledMics.watch, .both] {
            p.microphones = target
            for (lead, left) in [(720, 600), (300, 270), (45, 15), (25, 15), (20, 15)] {
                p.revision = start.addingTimeInterval(-Double(lead))
                let prep = try #require(ReminderAlert(preparing: p))
                #expect(prep.fire == start.addingTimeInterval(-Double(left)))
            }
            p.revision = start.addingTimeInterval(-19)
            #expect(ReminderAlert(preparing: p) == nil)
        }
    }

    @Test func lateReadinessLossHasOneFixedDeadlineAcrossPartialRecoveryAndDismissal() throws {
        var p = preset
        p.microphones = .both
        p.prepareEarly = true
        p.revision = start.addingTimeInterval(-86400)
        let now = start.addingTimeInterval(-300)
        let index = LibraryIndex(presets: [p])
        let stale = ReminderAlert.preparationNotices([p], in: index,
            previouslyReady: [p.id: p.revision.addingTimeInterval(-1)], at: now)
        #expect(ReminderUpdate(alerts: [:], notices: stale, pending: [], delivered: [], now: now).missing.isEmpty)
        let lost = ReminderAlert.preparationNotices([p], in: index,
            previouslyReady: [p.id: p.revision], at: now)
        let alert = try #require(lost[p.id])
        #expect(alert.fire == now.addingTimeInterval(5))
        #expect(alert.command.needs == .both)
        let partial = ReminderAlert.preparationNotices([p], in: index, readyPhone: p,
            keeping: lost, at: now.addingTimeInterval(1))
        #expect(partial[p.id]?.command.needs == .watch)
        #expect(partial[p.id]?.fire == alert.fire)
        let refresh = ReminderAlert.preparationNotices([p], in: index, readyPhone: p, keeping: partial,
            previouslyReady: [p.id: p.revision], at: alert.fire.addingTimeInterval(1))
        #expect(refresh == partial)
        #expect(ReminderUpdate(alerts: [:], notices: refresh, pending: [], delivered: [], now: alert.fire).missing.isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, readyPhone: p, readyWatch: p,
            keeping: refresh, at: alert.fire).isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, keeping: partial, at: start).isEmpty)
    }

    @Test func secondMicrophoneLossAfterFirstWarningIsActionableExactlyOnce() throws {
        var p = preset
        p.microphones = .both
        p.prepareEarly = true
        p.revision = start.addingTimeInterval(-86400)
        let index = LibraryIndex(presets: [p])
        let now = start.addingTimeInterval(-300)
        let previous = [p.id: p.revision]
        for first in [ScheduledMics.phone, .watch] {
            let initial = ReminderAlert.preparationNotices([p], in: index,
                readyPhone: first == .watch ? p : nil, readyWatch: first == .phone ? p : nil,
                at: start.addingTimeInterval(-1800))
            let sent = try #require(initial[p.id])
            #expect(sent.command.needs == first && sent.fire < now)
            let lost = ReminderAlert.preparationNotices([p], in: index,
                keeping: initial, previouslyReady: previous, at: now)
            let alert = try #require(lost[p.id])
            #expect(alert.command.needs == .both && alert.fire == now.addingTimeInterval(5))
            let replacement = ReminderUpdate(alerts: [:], notices: lost, pending: [],
                                             delivered: [sent.command], now: now)
            #expect(replacement.removeDelivered == [sent.identifier])
            #expect(replacement.missing == [alert])
            let refresh = ReminderAlert.preparationNotices([p], in: index, keeping: lost,
                                                           at: now.addingTimeInterval(1))
            #expect(refresh == lost)
            let narrowed = ReminderAlert.preparationNotices([p], in: index,
                readyPhone: first == .phone ? p : nil, readyWatch: first == .watch ? p : nil,
                keeping: refresh, at: now.addingTimeInterval(2))
            #expect(narrowed[p.id]?.command.needs == (first == .phone ? .watch : .phone))
            #expect(narrowed[p.id]?.fire == alert.fire)
            let dismissed = ReminderUpdate(alerts: [:], notices: narrowed, pending: [], delivered: [], now: alert.fire)
            #expect(dismissed.missing.isEmpty)
            let recovered = ReminderAlert.preparationNotices([p], in: index,
                readyPhone: first == .watch ? p : nil, readyWatch: first == .phone ? p : nil,
                keeping: refresh, at: now.addingTimeInterval(2))
            let cancelled = ReminderUpdate(alerts: [:], notices: recovered,
                                           pending: [alert.command], delivered: [], now: now.addingTimeInterval(2))
            #expect(cancelled.removePending == [alert.identifier])
            #expect(cancelled.missing.isEmpty)
        }
    }

    @Test func watchOnlyLastSecondSaveHasOnePassiveWarningUntilAcknowledged() throws {
        var p = preset
        p.revision = start.addingTimeInterval(-10)
        let index = LibraryIndex()
        #expect(ReminderAlert(preparing: p) == nil)
        let notices = ReminderAlert.preparationNotices([p], in: index, at: p.revision)
        let check = try #require(notices[p.id])
        #expect(check.command.action == .checkWatch)
        #expect(check.fire == start.addingTimeInterval(8))
        #expect(check.command.action.informational)
        #expect(ReminderAlert.preparationNotices([p], in: index, readyWatch: p, at: p.revision).isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, confirmedWatch: p.id, at: start).isEmpty)
        #expect(ReminderAlert.preparationNotices([p], in: index, at: p.end).isEmpty)
        p.acknowledged = true
        #expect(ReminderAlert.preparationNotices([p], in: index, at: p.revision).isEmpty)
        p.acknowledged = false
        p.microphones = .both
        #expect(ReminderAlert.preparationNotices([p], in: index, at: p.revision).isEmpty)
    }

    @Test func watchReadinessRemovesOnlyPreparationAndNeverConfirmsLocalAudio() throws {
        var p = preset
        p.microphones = .both
        p.acknowledged = true
        let now = start.addingTimeInterval(-85)
        let index = LibraryIndex(presets: [p])
        let active = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
        let startAction = try #require(active[p.id])
        let notices = ReminderAlert.preparationNotices([p], in: index, at: now)
        let prep = try #require(notices[p.id])
        let before = ReminderUpdate(alerts: active, notices: notices, pending: [], delivered: [], now: now)
        #expect(before.missing == [prep, startAction])
        let ready = ReminderAlert.preparationNotices([p], in: index, readyWatch: p, at: now)
        let after = ReminderUpdate(alerts: active, notices: ready, pending: [prep.command, startAction.command],
                                   delivered: [prep.command], now: now)
        #expect(after.removePending == [prep.identifier])
        #expect(after.removeDelivered == [prep.identifier])
        #expect(after.missing.isEmpty)

        var gate = ReminderResponseGate()
        gate.receive(startAction.command)
        gate.receive(prep.command)
        #expect(gate.take(from: active, active: true, at: startAction.fire) == startAction.command)
    }

    @Test func watchNoticeFollowsTheRevisionAndCleansUpOnCancellationOrStop() throws {
        var old = preset
        old.microphones = .watch
        let now = start.addingTimeInterval(-80)
        let previous = try #require(ReminderAlert(preparing: old))
        var edited = old
        edited.revision = now
        edited.start.addTimeInterval(60)
        var index = LibraryIndex()
        let notices = ReminderAlert.preparationNotices([edited], in: index, readyWatch: old, at: now)
        let current = try #require(notices[edited.id])
        let changes = ReminderUpdate(alerts: [:], notices: notices, pending: [previous.command],
                                     delivered: [previous.command], now: now)
        #expect(changes.removePending == [previous.identifier])
        #expect(changes.removeDelivered == [previous.identifier])
        #expect(changes.missing == [current])
        #expect(!current.accepts(previous.command, at: current.fire))
        #expect(ReminderAlert.preparationNotices([edited], in: index, enabled: false, at: now).isEmpty)
        index.finished.insert(edited.id)
        #expect(ReminderAlert.preparationNotices([edited], in: index, at: now).isEmpty)
        index.finished.remove(edited.id)
        index.deleted.insert(edited.id)
        #expect(ReminderAlert.preparationNotices([edited], in: index, at: now).isEmpty)
        index.deleted.remove(edited.id)
        edited.cancelled = true
        #expect(ReminderAlert.preparationNotices([edited], in: index, at: now).isEmpty)
    }

    @Test func stoppedMeetingCleansUpOnlyItsOwnPendingAndDeliveredActions() throws {
        let first = preset
        let second = preset
        let stopped = try #require(ReminderAlert(preset: first))
        let current = try #require(ReminderAlert(preset: second))
        let expired = try #require(ReminderAlert(recording: first.id, end: first.end, now: start))
        let plan = ReminderUpdate(alerts: [second.id: current],
                                  pending: [expired.command], delivered: [stopped.command, current.command],
                                  now: start)
        #expect(plan.removePending == [expired.identifier])
        #expect(plan.removeDelivered == [stopped.identifier])
        #expect(plan.missing.isEmpty)
    }

    @Test func replacedScheduleDeletesItsOldRevisionAndPlansOneReplacement() throws {
        var changed = preset
        let old = try #require(ReminderAlert(preset: changed))
        changed.revision = changed.revision.addingTimeInterval(8)
        let new = try #require(ReminderAlert(preset: changed))
        let edit = ReminderUpdate(alerts: [changed.id: new], pending: [old.command], delivered: [], now: start)
        #expect(edit.removePending == [old.identifier])
        #expect(edit.missing == [new])
        let settled = ReminderUpdate(alerts: [changed.id: new], pending: [new.command], delivered: [], now: start)
        #expect(settled.removePending.isEmpty && settled.removeDelivered.isEmpty && settled.missing.isEmpty)
    }

    @Test func lateNotificationCleanupKeepsCurrentEndWarningAndSkipsMissedStart() throws {
        let p = preset
        let old = try #require(ReminderAlert(preset: p))
        let warning = try #require(ReminderAlert(recording: p.id, end: p.end, now: start))
        let active = ReminderUpdate(alerts: [p.id: warning], pending: [old.command, warning.command],
                                    delivered: [old.command], now: start)
        #expect(active.removePending == [old.identifier])
        #expect(active.removeDelivered == [old.identifier])
        #expect(active.missing.isEmpty)
        let missed = ReminderUpdate(alerts: [p.id: old], pending: [], delivered: [], now: start.addingTimeInterval(9))
        #expect(missed.missing.isEmpty)
        let expired = ReminderUpdate(alerts: [p.id: warning], pending: [], delivered: [warning.command], now: p.end)
        #expect(expired.removeDelivered == [warning.identifier])
        #expect(expired.missing.isEmpty)
    }

    @Test func fallbackWaitsForForegroundAttemptAndExpiresAtEnd() throws {
        let p = preset
        let alert = try #require(ReminderAlert(preset: p))
        #expect(alert.fire == p.start.addingTimeInterval(8))
        #expect(alert.command.action == .start)
        #expect(!alert.accepts(alert.command, at: p.start.addingTimeInterval(-1)))
        #expect(alert.accepts(alert.command, at: alert.fire))
        #expect(!alert.accepts(alert.command, at: p.end))

        var short = p
        short.end = p.start.addingTimeInterval(6)
        let brief = try #require(ReminderAlert(preset: short))
        #expect(brief.fire == p.start.addingTimeInterval(2))
        short.end = p.start
        #expect(ReminderAlert(preset: short) == nil)
    }

    @Test func notificationOpensOnlyAfterActiveReloadAndOnlyOnce() throws {
        let p = preset
        let alert = try #require(ReminderAlert(preset: p))
        let instant = ContinuousClock.now
        var gate = ReminderResponseGate()
        gate.receive(alert.command, now: instant)
        var index = LibraryIndex()
        _ = index.merge(p)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        let plan = ReminderAlert.reconcile(restored, keeping: [:], enabled: true, at: alert.fire)
        #expect(gate.take(from: plan, active: false, at: alert.fire, now: instant) == nil)
        let launch = instant.advanced(by: .seconds(2))
        #expect(gate.take(from: plan, active: true, at: alert.fire, now: launch) == alert.command)
        gate.receive(alert.command, now: launch)
        #expect(gate.take(from: plan, active: true, at: alert.fire, now: launch) == nil)
    }

    @Test func staleLaunchAndRepeatedResponseCannotExtendStartDeadline() throws {
        let p = preset
        let alert = try #require(ReminderAlert(preset: p))
        let plan = [p.id: alert]
        let now = ContinuousClock.now
        var gate = ReminderResponseGate()
        gate.receive(alert.command, now: now)
        gate.receive(alert.command, now: now.advanced(by: .seconds(9)))
        let expired = gate.take(from: plan, active: true, at: alert.fire, now: now.advanced(by: .seconds(10)))
        #expect(expired == nil)
        #expect(gate.take(from: plan, active: true, at: alert.fire, now: now) == nil)
    }

    @Test func oldRevisionCannotStartEditedMeetingEvenWhenTimesOverlap() throws {
        var p = preset
        let old = try #require(ReminderAlert(preset: p))
        p.revision = p.revision.addingTimeInterval(1)
        var index = LibraryIndex()
        _ = index.merge(p)
        let plan = ReminderAlert.reconcile(index, keeping: [p.id: old], enabled: true, at: old.fire)
        let updated = try #require(plan[p.id])
        #expect(updated.identifier == old.identifier)
        #expect(!updated.accepts(old.command, at: old.fire))
        #expect(updated.accepts(updated.command, at: old.fire))
        var gate = ReminderResponseGate()
        gate.receive(old.command)
        #expect(gate.take(from: plan, active: true, at: old.fire) == nil)
        gate.receive(updated.command)
        gate.cancel(p.id)
        #expect(gate.take(from: plan, active: true, at: old.fire) == nil)
    }

    @Test func practiceCancellationDeletionAndCompletionDisarmTheAlert() throws {
        let p = preset
        let alert = try #require(ReminderAlert(preset: p))
        var index = LibraryIndex()
        _ = index.merge(p)
        let plan = [p.id: alert]
        #expect(ReminderAlert.reconcile(index, keeping: plan, enabled: false, at: start).isEmpty)
        #expect(ReminderAlert.reconcile(index, keeping: plan, enabled: true, at: p.end).isEmpty)
        index.finished.insert(p.id)
        #expect(ReminderAlert.reconcile(index, keeping: plan, enabled: true, at: start).isEmpty)
        index.finished.remove(p.id)
        index.deleted.insert(p.id)
        #expect(ReminderAlert.reconcile(index, keeping: plan, enabled: true, at: start).isEmpty)
        index.deleted.remove(p.id)
        index.presets[0].cancelled = true
        #expect(ReminderAlert.reconcile(index, keeping: plan, enabled: true, at: start).isEmpty)
    }

    @Test func confirmedRecordingReplacesStartAndExtensionInvalidatesPriorWarning() throws {
        let p = preset
        let initial = try #require(ReminderAlert(preset: p))
        let warning = try #require(ReminderAlert(recording: p.id, end: p.end, now: start))
        #expect(warning.fire == p.end.addingTimeInterval(-60))
        #expect(warning.command.action == .extend)
        #expect(warning.identifier != initial.identifier)
        #expect(!warning.accepts(initial.command, at: warning.fire))
        #expect(!warning.accepts(warning.command, at: warning.fire.addingTimeInterval(-1)))
        #expect(warning.accepts(warning.command, at: warning.fire))
        #expect(!warning.accepts(warning.command, at: p.end))

        let later = try #require(ReminderAlert(recording: p.id, end: p.end.addingTimeInterval(900), now: warning.fire))
        #expect(later.identifier == warning.identifier)
        #expect(!later.accepts(warning.command, at: later.fire))
        var index = LibraryIndex()
        _ = index.merge(p)
        let live = ReminderAlert.reconcile(index, keeping: [p.id: later], enabled: true, at: p.end)
        #expect(live[p.id] == later)
        let cold = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: p.end)
        #expect(cold.isEmpty)
        #expect(ReminderAlert(recording: p.id, end: p.end, now: p.end.addingTimeInterval(-1)) == nil)
    }
}
