import Foundation
import Testing
@testable import WaxJotCore

@Suite("Scheduled iPhone recordings")
struct CalendarStartTests {
    let booking = Date(timeIntervalSinceReferenceDate: 832_000_000)

    func appointment(day: Int = 90, offset: TimeInterval = 0) throws -> Preset {
        let start = booking.addingTimeInterval(Double(day) * 86400 + offset)
        return Preset(title: "Appointment", start: start, end: start.addingTimeInterval(1800),
                      revision: booking, microphones: .phone, prepareEarly: true, calendarStart: true)
    }

    @Test func laterAppointmentDoesNotOpenItsMicrophoneOneHourEarly() throws {
        let a = try appointment(day: 1)
        let b = try appointment(day: 180)
        var index = LibraryIndex(presets: [a, b])
        index.finished.insert(a.id)
        let restored = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(!b.mayPrepare(on: .phone, at: b.start.addingTimeInterval(-3600), in: restored))
        #expect(ReminderAlert.preparationNotices([b], in: restored, at: booking).isEmpty)
    }

    @Test func onlyTheNextDirectPhoneTimerCanUseAnExistingSession() throws {
        var a = try appointment()
        a.calendarStart = nil
        var b = try appointment(offset: 2100)
        b.calendarStart = nil
        var later = try appointment(offset: 4000)
        later.calendarStart = nil
        var index = LibraryIndex(presets: [later, b, a])
        func next() -> Preset? { index.followingPhoneTimer(after: a.id, endedAt: a.end, now: a.end) }
        #expect(next() == b)
        #expect(index.followingPhoneTimer(after: a.id, endedAt: a.end, now: a.end.addingTimeInterval(-1)) == nil)
        #expect(index.followingPhoneTimer(after: a.id, endedAt: a.end, now: b.start) == nil)
        index.presets[1].cancelled = true
        #expect(next() == later)
        index.presets[1] = b
        index.presets[1].prepareEarly = nil
        #expect(next() == nil)
        index.presets[1] = b
        index.presets[1].calendarStart = true
        #expect(next() == nil)
        index.presets[1] = b
        index.requestStop(b.id)
        // A Stop marks the appointment finished, so it cannot take the
        // microphone or block a later, independently approved appointment.
        #expect(next() == later)
        index.confirmStop(b.id)
        index.finished.remove(b.id)
        index.presets[1].microphones = .watch
        index.presets[1].iPhoneBackup = true
        #expect(next() == nil)
        index.presets = [a,b]
        index.presets[0].calendarStart = true
        #expect(next() == nil)
        var tomorrow = try appointment(day: 91)
        tomorrow.calendarStart = nil
        index.presets = [a, tomorrow]
        #expect(next() == nil)
        index.presets = [a, b, try appointment(offset: 2600)]
        #expect(next() == nil)
    }

    @Test func invalidCalendarOptionsCannotTurnIntoADirectPhoneTimer() throws {
        var first = try appointment()
        var second = try appointment(offset: 2100)
        second.calendarStart = nil
        for source in [ScheduledMics.watch, .phone] {
            first.microphones = source
            first.reserveOnSave = true
            let index = LibraryIndex(presets: [first, second])
            #expect(index.followingPhoneTimer(after: first.id, endedAt: first.end, now: first.end) == nil)
        }
    }

    @Test func eachCalendarBookingGetsItsOwnTriggerAndMissedStartWarning() throws {
        let plans = try [appointment(day: 1), appointment(day: 1, offset: 3600), appointment(day: 180)]
        let index = LibraryIndex(presets: plans)
        let alerts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: booking)
        let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: booking)
        #expect(ReminderAlert.calendarChecks(in: index, enabled: false, at: booking).isEmpty)
        let update = ReminderUpdate(alerts: alerts, backupChecks: checks, pending: [], delivered: [], now: booking)
        for p in plans {
            let requests = update.missing.filter { $0.command.id == p.id }
            #expect(requests.map(\.fire) == [p.start, p.start.addingTimeInterval(8)])
        }
    }

    @Test func secondTimerWaitsForFirstTimerToCloseBeforeWarning() throws {
        var a = try appointment()
        a.calendarStart = nil
        var b = try appointment(offset: 2100)
        b.calendarStart = nil
        var index = LibraryIndex(presets: [a, b])
        let now = a.start.addingTimeInterval(-700)
        let waiting = ReminderAlert.preparationNotices([a,b], in: index, readyPhone: a, at: now)
        #expect(waiting[a.id] == nil)
        #expect(waiting[b.id]?.fire == a.end.addingTimeInterval(5))
        index.finished.insert(a.id)
        let ready = ReminderAlert.preparationNotices([a,b], in: index, readyPhone: b,
                                                      keeping: waiting, at: a.end)
        #expect(ready.isEmpty)
        let failed = ReminderAlert.preparationNotices([a,b], in: index, keeping: waiting, at: a.end)
        #expect(failed[b.id]?.fire == a.end.addingTimeInterval(5))
        #expect(failed[b.id]?.command == waiting[b.id]?.command)
    }

    @Test func automaticClaimsArePerBookingAndSurviveRelaunch() throws {
        let first = try appointment(day: 1)
        let second = try appointment(day: 1, offset: 1800)
        var cancelled = try appointment(day: 14)
        cancelled.cancelled = true
        let last = try appointment(day: 170)
        var index = LibraryIndex(presets: [last, cancelled, second, first])
        for plan in [first, second, last] {
            let early = index.claimShortcut(for: plan, at: plan.start.addingTimeInterval(-0.01))
            let firstClaim = index.claimShortcut(for: plan, at: plan.start)
            #expect(!early && firstClaim)
            index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
            let duplicate = index.claimShortcut(for: plan, at: plan.start.addingTimeInterval(0.2))
            #expect(!duplicate)
        }
        let cancelledClaim = index.claimShortcut(for: cancelled, at: cancelled.start)
        #expect(!cancelledClaim)
    }

    @Test func aLateSystemDeliverySurvivesReplanningUntilTheClaim() throws {
        let p = try appointment()
        var index = LibraryIndex(presets: [p])
        let due = p.start.addingTimeInterval(0.1)
        let issued = try #require(ReminderAlert.calendarChecks(in: index, enabled: true, at: booking)[p.id])
        let keep = ReminderAlert.calendarChecks(in: index, enabled: true, at: due)
        let update = ReminderUpdate(alerts: [:], backupChecks: keep, pending: [issued.command], delivered: [], now: due)
        #expect(update.removePending.isEmpty && update.missing.isEmpty)
        let claimed = index.claimShortcut(for: p, at: due)
        #expect(claimed)
        #expect(ReminderAlert.calendarChecks(in: index, enabled: true, at: due).isEmpty)
    }

    @Test func sixMonthsRollForwardWithoutReopeningOrLosingProtection() throws {
        let plans = try (1...180).map { try appointment(day: $0) }
        var index = LibraryIndex(presets: plans.reversed())
        var pending = [ReminderAlert.Command]()
        var now = booking
        for (i, plan) in plans.enumerated() {
            let alerts = ReminderAlert.reconcile(index, keeping: [:], enabled: true, at: now)
            let checks = ReminderAlert.calendarChecks(in: index, enabled: true, at: now)
            let change = ReminderUpdate(alerts: alerts, backupChecks: checks, pending: pending,
                                        delivered: [], now: now)
            pending.removeAll { change.removePending.contains($0.action.identifier($0.id)) }
            pending += change.missing.map(\.command)
            try #require(pending.count <= 64)
            let wakes = Set(pending.filter { $0.action == .calendarStart }.map(\.id))
            let warnings = Set(pending.filter { $0.action == .start }.map(\.id))
            try #require(wakes == warnings && wakes.contains(plan.id))
            if i == 0 {
                // If the OS never runs another action, one independent warning
                // must survive to report the calendar stopped advancing.
                try #require(pending.count == 2 * wakes.count + 1)
            }
            now = plan.start.addingTimeInterval(1)
            let started = index.claimShortcut(for: plan, at: now)
            try #require(started)
            index.finished.insert(plan.id)
            now = plan.end
            if i.isMultiple(of: 15) {
                index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
            }
        }
    }

    @Test func shortcutReceiptIsSeparateFromRecorderAdmissionAndSurvivesReload() throws {
        let p = try appointment()
        var index = LibraryIndex(presets: [p])
        index.noteBackup(.scheduled, for: p.id, at: booking)
        let wake = p.start.addingTimeInterval(1)
        index.noteCalendarAction(for: p, at: booking)
        #expect(index.backupHistory?[p.id]?.calendarActionAt == nil)
        index.noteCalendarAction(for: p, at: wake)
        index.noteCalendarAction(for: p, at: wake.addingTimeInterval(1))
        index = try JSONDecoder().decode(LibraryIndex.self, from: JSONEncoder().encode(index))
        #expect(index.backupHistory?[p.id]?.calendarActionAt == wake)
        #expect(index.backupHistory?[p.id]?.calendarClaimedAt == nil)
        #expect(index.dueCalendarStart(at: wake) == p)
        var later = p
        later.revision = booking.addingTimeInterval(1)
        var edited = LibraryIndex(presets: [later])
        edited.noteCalendarAction(for: p, at: wake)
        #expect(edited.backupHistory?[p.id]?.calendarActionAt == nil)
    }

    @Test func delayedAndAmbiguousWakesStayOff() throws {
        let p = try appointment()
        var index = LibraryIndex(presets: [p])
        #expect(index.dueCalendarStart(at: p.start.addingTimeInterval(29)) == p)
        #expect(index.dueCalendarStart(at: p.start.addingTimeInterval(30)) == nil)
        #expect(index.dueCalendarStart(at: p.end) == nil)
        #expect(index.nextShortcutBackup(at: p.start.addingTimeInterval(-30)) == nil)
        let overlapping = try appointment(offset: 60)
        index.presets.append(overlapping)
        #expect(index.dueCalendarStart(at: p.start) == nil)
        var moved = p
        moved.start = p.start.addingTimeInterval(86400)
        moved.end = p.end.addingTimeInterval(86400)
        moved.revision = booking.addingTimeInterval(30)
        index = LibraryIndex(presets: [moved])
        let stale = index.claimShortcut(for: p, at: p.start)
        #expect(!stale)
        #expect(index.dueCalendarStart(at: moved.start) == moved)
        for key in [\Preset.calendarStart, \.prepareEarly] {
            var ordinary = p
            ordinary[keyPath: key] = nil
            let other = LibraryIndex(presets: [ordinary])
            #expect(other.dueCalendarStart(at: p.start) == nil)
            #expect(ReminderAlert.calendarChecks(in: other, enabled: true, at: booking).isEmpty)
        }
        for target in [ScheduledMics.both, .watch] {
            var alternate = p
            alternate.microphones = target
            alternate.iPhoneBackup = true
            let other = LibraryIndex(presets: [alternate])
            #expect(other.dueCalendarStart(at: p.start) == nil)
            #expect(other.nextShortcutBackup(at: p.start.addingTimeInterval(-30)) == nil)
        }
    }
}
