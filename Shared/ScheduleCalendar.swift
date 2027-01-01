#if !os(watchOS)
import Foundation

extension Preset {
    /// The card follows the planner's actual handoff and recovery deadlines.
    /// This only describes the plan. It cannot confirm notification delivery.
    func plannedWatchWarning(in notices: [UUID: ReminderAlert]) -> Date? {
        guard !cancelled, target.includes(.watch), let notice = notices[id],
              notice.command.id == id, notice.command.revision == revision,
              notice.command.action == .prepare, notice.command.watchFallback,
              notice.command.needs?.includes(.watch) == true,
              notice.expires == start else { return nil }
        return notice.fire
    }
}

extension LibraryIndex {
    /// Preview a handoff with the same queue and eligibility checks as the recorder.
    /// Only a clean finish can confer control of the input at recording time.
    func watchPredecessor(for draft: Preset, at now: Date) -> Preset? {
        guard draft.microphones == .watch, draft.prepareEarly == true, !draft.cancelled,
              !WatchIntentWindow.isLocalFixture(draft.id), !draft.usesPhoneBackup,
              draft.start > now, draft.end > draft.start, !draft.usesFiveMinuteWatchStandby,
              !presets.contains(where: {
                  $0.id != draft.id && !$0.cancelled && !finished.contains($0.id) &&
                      !deleted.contains($0.id) && $0.start < draft.end && $0.end > draft.start
              }),
              let prior = presets.filter({
                  $0.id != draft.id && $0.target.includes(.watch) && !$0.cancelled &&
                      !finished.contains($0.id) && !deleted.contains($0.id) &&
                      $0.end > now && $0.end < draft.start
              }).max(by: { $0.end < $1.end }),
              prior.end > prior.start, !prior.usesFiveMinuteWatchStandby,
              !WatchIntentWindow.isLocalFixture(prior.id),
              draft.start.timeIntervalSince(prior.end) >= 30 else { return nil }
        var preview = self
        preview.presets.removeAll { $0.id == draft.id }
        preview.presets.append(draft)
        return preview.followingWatchTimer(after: prior.id, endedAt: prior.end, now: prior.end) == draft
            ? prior : nil
    }

    /// A separate, unsaved Watch-only draft. Never disable backup on a saved meeting.
    func nextWatchDraft(after prior: Preset, at now: Date, calendar: Calendar) -> Preset? {
        guard prior.microphones == .watch, prior.start > now, prior.prepareEarly == true,
              !prior.cancelled, prior.iPhoneBackup != true, prior.reserveOnSave != true,
              !prior.usesFiveMinuteWatchStandby, let day = calendar.dateInterval(of: .day, for: prior.start),
              let minute = calendar.dateInterval(of: .minute, for: prior.end) else { return nil }
        // Leave at least a full minute to save, close and hand off the first file.
        let start = (minute.start == prior.end ? minute.start : minute.end).addingTimeInterval(60)
        var end = min(start.addingTimeInterval(3600), day.end)
        for other in presets where other.id != prior.id && !other.cancelled &&
            !finished.contains(other.id) && !deleted.contains(other.id) && other.end > prior.end {
            // Inserting a meeting must leave room for the *next* file to open too.
            end = min(end, other.target.includes(.watch) ? other.start.addingTimeInterval(-60) : other.start)
        }
        guard let finish = calendar.dateInterval(of: .minute, for: end)?.start,
              finish.timeIntervalSince(start) >= 60 else { return nil }
        let draft = Preset(title: "", start: start, end: finish, revision: now,
                           microphones: .watch, prepareEarly: true)
        return watchPredecessor(for: draft, at: now) == prior ? draft : nil
    }
}

/// A local calendar view of the saved instants. Browsing months never edits a schedule.
struct ScheduleCalendar {
    enum Status { case past, active, upcoming }

    private let calendar: Calendar
    private let now: Date
    private let presets: [Preset]
    private let finished: Set<UUID>

    init(index: LibraryIndex, now: Date, calendar: Calendar = .current) {
        self.calendar = calendar
        self.now = now
        finished = index.finished
        presets = index.presets.filter {
            !$0.cancelled && !index.deleted.contains($0.id) && $0.start < $0.end
        }.sorted { $0.start < $1.start }
    }

    var weekdays: [String] {
        let names = calendar.shortStandaloneWeekdaySymbols
        let offset = calendar.firstWeekday - 1
        return Array(names.dropFirst(offset) + names.prefix(offset))
    }

    func shifting(_ date: Date, months: Int) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .month, value: months, to: date) ?? date)
    }

    /// Keep complete rows, even when a month starts on the last day of the week.
    func cells(in date: Date) -> [Date?] {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        let offset = (calendar.component(.weekday, from: month.start) - calendar.firstWeekday + 7) % 7
        var cells = [Date?](repeating: nil, count: offset)
        var day = month.start
        while day < month.end {
            cells.append(day)
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            day = next
        }
        while !cells.count.isMultiple(of: 7) { cells.append(nil) }
        return cells
    }

    func appointments(on date: Date) -> [Preset] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        // A meeting ending at midnight belongs to the previous day only.
        return presets.filter { $0.start < day.end && $0.end > day.start }
    }

    /// Active means the scheduled time is in progress. Only the recorder
    /// can confirm that a microphone actually started.
    func status(of preset: Preset) -> Status {
        if finished.contains(preset.id) || preset.end.timeIntervalSince(now) <= 0 { return .past }
        return preset.start > now ? .upcoming : .active
    }

    func status(on date: Date, appointments cached: [Preset]? = nil) -> Status? {
        let matches = cached ?? appointments(on: date)
        guard !matches.isEmpty else { return nil }
        if matches.allSatisfy({ status(of: $0) == .past }) { return .past }
        switch calendar.compare(date, to: now, toGranularity: .day) {
        case .orderedAscending: return .past
        case .orderedDescending: return .upcoming
        case .orderedSame:
            return matches.contains { status(of: $0) == .active } ? .active : .upcoming
        }
    }

    /// Prefer ten minutes from now for today, or 9 a.m. local time on a future day.
    /// Never silently change the selected day, even just before midnight.
    func draftInterval(on date: Date, lead: TimeInterval = 600) -> DateInterval? {
        guard let day = calendar.dateInterval(of: .day, for: date),
              let nextMinute = calendar.dateInterval(of: .minute, for: now)?.end,
              nextMinute < day.end else { return nil }
        var earliest = max(day.start, nextMinute)
        let target: Date
        if day.start > now {
            target = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day.start) ?? day.start
        } else {
            target = now.addingTimeInterval(lead)
        }
        let preferred = max(earliest, minuteStart(min(target, day.end.addingTimeInterval(-60))))

        // Prefer a full hour from the suggested time. If the rest of the day
        // is busy, use the last earlier hour, then the longest shorter gap.
        // Keep both endpoints on whole minutes, including imported bookings.
        var earlierSlot: DateInterval?
        var shorterSlot: DateInterval?
        for item in presets where !finished.contains(item.id) && item.end > earliest {
            let start = max(earliest, preferred)
            let finish = minuteStart(item.start)
            if finish.timeIntervalSince(start) >= 3600 {
                return DateInterval(start: start, duration: 3600)
            }
            let available = finish.timeIntervalSince(earliest)
            if available >= 3600 {
                earlierSlot = DateInterval(start: finish.addingTimeInterval(-3600), end: finish)
            } else if available >= 60 && available > (shorterSlot?.duration ?? 0) {
                shorterSlot = DateInterval(start: earliest, end: finish)
            }
            earliest = minuteStart(item.end)
            if earliest < item.end { earliest.addTimeInterval(60) }
            if earliest.timeIntervalSince(day.end) >= 0 { return earlierSlot ?? shorterSlot }
        }
        return DateInterval(start: max(earliest, preferred), duration: 3600)
    }

    private func minuteStart(_ date: Date) -> Date {
        calendar.dateInterval(of: .minute, for: date)?.start ?? date
    }
}
#endif
