import Foundation
import Testing
@testable import WaxJotCore

@Suite("Scheduled recording calendar")
struct ScheduleCalendarTests {
    @Test func cardFollowsPlannedHandoffAndRejectsOtherRevisions() throws {
        let now = date(2028, 4, 8)
        let prior = Preset(title: "First", start: date(2028, 4, 9, 8), end: date(2028, 4, 9, 9),
                           revision: now, microphones: .watch, prepareEarly: true)
        var next = Preset(title: "Next", start: date(2028, 4, 9, 9, 5), end: date(2028, 4, 9, 10),
                          revision: now, microphones: .watch, prepareEarly: true)
        let phone = LibraryIndex()
        let paired = ReminderAlert.preparationNotices([next, prior], in: phone, at: now)
        #expect(next.plannedWatchWarning(in: paired) == prior.end.addingTimeInterval(5))
        let alone = ReminderAlert.preparationNotices([next], in: phone, at: now)
        #expect(next.plannedWatchWarning(in: alone) == next.start.addingTimeInterval(-300))
        let ready = ReminderAlert.preparationNotices([next], in: phone, readyWatch: next, at: now)
        #expect(next.plannedWatchWarning(in: ready) == nil)
        let loss = next.start.addingTimeInterval(-120)
        let grace = ReminderAlert.preparationNotices([next], in: phone,
                                                    previouslyReady: [next.id: next.revision], at: loss)
        #expect(next.plannedWatchWarning(in: grace) == loss.addingTimeInterval(5))
        next.revision = now.addingTimeInterval(1)
        #expect(next.plannedWatchWarning(in: paired) == nil)
        next.microphones = .both
        let missingPhone = ReminderAlert.preparationNotices([next], in: phone, readyWatch: next, at: now)
        #expect(missingPhone[next.id]?.command.needs == .phone)
        #expect(next.plannedWatchWarning(in: missingPhone) == nil)
        next.microphones = .watch
        next.iPhoneBackup = true
        let backup = ReminderAlert.preparationNotices([next], in: phone, at: now)
        #expect(next.plannedWatchWarning(in: backup) == next.start.addingTimeInterval(-300))
        next.cancelled = true
        #expect(next.plannedWatchWarning(in: backup) == nil)
    }

    @Test func nextWatchDraftRespectsHandoffGapAndNeverEditsExistingTimers() throws {
        let now = date(2028, 4, 7)
        let prior = Preset(title: "First", start: date(2028, 4, 9, 8), end: date(2028, 4, 9, 9),
                           revision: now, microphones: .watch, prepareEarly: true)
        let later = Preset(title: "Later", start: date(2028, 4, 9, 9, 35), end: date(2028, 4, 9, 10),
                           revision: now, microphones: .phone)
        let queue = LibraryIndex(presets: [later, prior])
        let next = try #require(queue.nextWatchDraft(after: prior, at: now, calendar: calendar))
        #expect(queue.presets == [later, prior])
        #expect(next.id != prior.id && next.title.isEmpty && !next.acknowledged)
        #expect(next.start == prior.end.addingTimeInterval(60) && next.end == later.start)
        #expect(next.microphones == .watch && next.prepareEarly == true)
        #expect(!next.usesPhoneBackup && !next.usesCalendarStart && next.reserveOnSave == nil)
        #expect(queue.watchPredecessor(for: next, at: now) == prior)
        var changed = next
        changed.start = prior.end
        #expect(queue.watchPredecessor(for: changed, at: now) == nil)
        changed = next
        changed.iPhoneBackup = true
        #expect(queue.watchPredecessor(for: changed, at: now) == nil)
        var busy = queue
        busy.requestStop(prior.id)
        #expect(busy.nextWatchDraft(after: prior, at: now, calendar: calendar) == nil)
        #expect(queue.nextWatchDraft(after: prior, at: prior.end, calendar: calendar) == nil)
        for change: (inout Preset) -> Void in [
            { $0.iPhoneBackup = true }, { $0.microphones = .both }, { $0.cancelled = true },
            { $0.prepareEarly = false }, { $0.reserveOnSave = true }, { $0.fiveMinuteWatchStandby = true }
        ] {
            var other = prior
            change(&other)
            let bookings = LibraryIndex(presets: [other])
            #expect(bookings.nextWatchDraft(after: other, at: now, calendar: calendar) == nil)
        }
    }

    @Test func insertionAllowsTimeForBothHandoffsAndNeverCrowdsAnExistingTimer() throws {
        let now = date(2028, 4, 7)
        let first = Preset(title: "First", start: date(2028, 4, 9, 8), end: date(2028, 4, 9, 9),
                           revision: now, microphones: .watch, prepareEarly: true)
        var last = Preset(title: "Last", start: date(2028, 4, 9, 9, 45), end: date(2028, 4, 9, 10),
                          revision: now, microphones: .watch, prepareEarly: true)
        for gap in [180, 2700, 3660, 3680] {
            last.start = first.end.addingTimeInterval(Double(gap))
            last.end = last.start.addingTimeInterval(600)
            var index = LibraryIndex(presets: [last, first])
            let middle = try #require(index.nextWatchDraft(after: first, at: now, calendar: calendar))
            #expect(last.start.timeIntervalSince(middle.end) >= 60)
            index.presets.append(middle)
            #expect(index.followingWatchTimer(after: first.id, endedAt: first.end, now: first.end) == middle)
            #expect(index.followingWatchTimer(after: middle.id, endedAt: middle.end, now: middle.end) == last)
        }
        last.start = first.end.addingTimeInterval(170)
        let tight = LibraryIndex(presets: [last, first])
        #expect(tight.nextWatchDraft(after: first, at: now, calendar: calendar) == nil)
    }

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.locale = Locale(identifier: "en_US")
        result.timeZone = TimeZone(identifier: "America/Denver")!
        result.firstWeekday = 1
        return result
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func weeksAlignWithLocalWeekdayOrderAcrossLeapDayAndYearBoundary() {
        let jan = date(2028, 1, 31, 18)
        let grid = ScheduleCalendar(index: LibraryIndex(), now: jan, calendar: calendar)
        #expect(grid.weekdays == ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"])
        let feb = grid.shifting(jan, months: 1)
        #expect(feb == date(2028, 2, 29))
        #expect(grid.shifting(jan, months: -1) == date(2027, 12, 31))
        let cells = grid.cells(in: feb)
        #expect(cells.count == 35)
        #expect(cells.prefix(2).allSatisfy { $0 == nil })
        #expect(cells.compactMap { $0 } == (1...29).map { date(2028, 2, $0) })
        #expect(cells.suffix(4).allSatisfy { $0 == nil })

        var mondayFirst = calendar
        mondayFirst.firstWeekday = 2
        let other = ScheduleCalendar(index: LibraryIndex(), now: jan, calendar: mondayFirst)
        #expect(other.weekdays == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        #expect(other.cells(in: feb).firstIndex(of: date(2028, 2, 1)) == 1)
        #expect(other.cells(in: jan).count == 42)
    }

    @Test func dayListAndMarkersRespectOverlapsCutoffsAndRetiredAppointments() {
        let now = date(2027, 3, 14, 9)
        let completed = Preset(title: "Morning", start: date(2027, 3, 14, 8), end: now)
        let later = Preset(title: "Afternoon", start: date(2027, 3, 14, 13), end: date(2027, 3, 14, 14))
        let overnight = Preset(title: "Trip", start: date(2027, 3, 13, 22), end: date(2027, 3, 16))
        let deleted = Preset(title: "Deleted", start: now, end: date(2027, 3, 17))
        let cancelled = Preset(title: "Cancelled", start: now, end: date(2027, 3, 17), cancelled: true)
        let invalid = Preset(title: "Empty", start: now, end: now)
        var index = LibraryIndex(presets: [later, cancelled, deleted, invalid, completed], deleted: [deleted.id])
        let mixed = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(mixed.status(of: completed) == .past)
        #expect(mixed.status(on: now) == .upcoming)
        index.finished.insert(later.id)
        let stopped = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(stopped.status(on: now) == .past)
        #expect(stopped.appointments(on: now).map(\.id) == [completed.id, later.id])
        index.presets.append(overnight)
        let grid = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(grid.appointments(on: now).map(\.id) == [overnight.id, completed.id, later.id])
        #expect(grid.status(on: date(2027, 3, 13)) == .past)
        #expect(grid.status(on: now) == .active)
        #expect(grid.status(on: date(2027, 3, 15)) == .upcoming)
        #expect(grid.status(on: date(2027, 3, 16)) == nil)
        #expect(grid.cells(in: now).compactMap { $0 } == (1...31).map { date(2027, 3, $0) })
    }

    @Test func draftStartsLocallyAndStaysOnTheSelectedDay() {
        let now = date(2027, 3, 13, 23, 55).addingTimeInterval(43)
        let grid = ScheduleCalendar(index: LibraryIndex(), now: now, calendar: calendar)
        #expect(grid.draftInterval(on: date(2027, 3, 12))?.start == nil)
        #expect(grid.draftInterval(on: now)?.start == date(2027, 3, 13, 23, 59))
        #expect(grid.draftInterval(on: date(2027, 3, 14))?.start == date(2027, 3, 14, 9))
        let lastMinute = ScheduleCalendar(index: LibraryIndex(), now: date(2027, 3, 13, 23, 59), calendar: calendar)
        #expect(lastMinute.draftInterval(on: now)?.start == nil)
        let earlier = ScheduleCalendar(index: LibraryIndex(), now: date(2027, 3, 14, 1, 55), calendar: calendar)
        #expect(earlier.draftInterval(on: date(2027, 3, 14))?.start == date(2027, 3, 14, 3, 5))
        #expect(earlier.draftInterval(on: date(2027, 3, 14), lead: 7200)?.start == date(2027, 3, 14, 4, 55))
    }

    @Test func draftAvoidsOverlapsAndSearchesEarlierIfTheRestOfTheDayIsTaken() {
        let now = date(2027, 4, 5)
        let day = date(2027, 4, 6)
        let first = Preset(title: "Kickoff", start: date(2027, 4, 6, 9, 30), end: date(2027, 4, 6, 10))
        let second = Preset(title: "Review", start: first.end, end: date(2027, 4, 6, 10, 30).addingTimeInterval(3))
        let last = Preset(title: "Later", start: date(2027, 4, 6, 11, 31), end: date(2027, 4, 6, 12))
        var index = LibraryIndex(presets: [last, second, first])
        let grid = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(grid.draftInterval(on: day)?.start == date(2027, 4, 6, 10, 31))
        index.presets = [Preset(title: "All day", start: date(2027, 4, 6, 9), end: date(2027, 4, 7))]
        let busy = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(busy.draftInterval(on: day)?.start == date(2027, 4, 6, 8))
        index.finished.insert(index.presets[0].id)
        let free = ScheduleCalendar(index: index, now: now, calendar: calendar)
        #expect(free.draftInterval(on: day)?.start == date(2027, 4, 6, 9))
    }

    @Test func addFindsShorterGapsAndDoesNotDraftOverAnAllDayMeeting() throws {
        let now = date(2027, 4, 5)
        let day = date(2027, 4, 6)
        let morning = Preset(title: "Shift", start: day, end: date(2027, 4, 6, 9, 12).addingTimeInterval(1))
        var evening = Preset(title: "Shift", start: date(2027, 4, 6, 9, 42), end: date(2027, 4, 7, 1))
        let grid = ScheduleCalendar(index: LibraryIndex(presets: [evening, morning]), now: now, calendar: calendar)
        let gap = try #require(grid.draftInterval(on: day))
        #expect(gap.start == date(2027, 4, 6, 9, 13))
        #expect(gap.end == evening.start)
        evening.start = morning.end
        let full = ScheduleCalendar(index: LibraryIndex(presets: [morning, evening]), now: now, calendar: calendar)
        #expect(full.draftInterval(on: day) == nil)
    }

    @Test func repeatedHourAndTravelUseTheDisplayedLocalDay() {
        let first = date(2027, 11, 7, 1, 5)
        let again = first.addingTimeInterval(3600)
        let recording = Preset(title: "Check-in", start: first, end: first.addingTimeInterval(900))
        let index = LibraryIndex(presets: [recording])
        let home = ScheduleCalendar(index: index, now: again, calendar: calendar)
        #expect(home.status(on: again) == .past)
        #expect(home.draftInterval(on: again)?.start == again.addingTimeInterval(600))
        #expect(home.cells(in: again).compactMap { $0 } == (1...30).map { date(2027, 11, $0) })

        var away = calendar
        away.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        let travel = ScheduleCalendar(index: index, now: again, calendar: away)
        let before = date(2027, 11, 6, 12)
        let after = date(2027, 11, 7, 12)
        #expect(home.appointments(on: before).isEmpty)
        #expect(travel.appointments(on: before) == [recording])
        #expect(travel.appointments(on: after).isEmpty)
    }
}
