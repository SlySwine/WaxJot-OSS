import Foundation

/// A hardware reservation counts elapsed time through sleep. If the user
/// moves the wall clock, its old deadline may now be outside the meeting.
struct PreparationClock {
    private let date: Date
    private let instant: ContinuousClock.Instant

    init(date: Date = .now, instant: ContinuousClock.Instant = .now) {
        self.date = date
        self.instant = instant
    }

    func matches(date now: Date = .now, instant current: ContinuousClock.Instant = .now) -> Bool {
        let elapsed = instant.duration(to: current)
        let difference = Duration.seconds(now.timeIntervalSince(date)) - elapsed
        return difference > .seconds(-2) && difference < .seconds(2)
    }
}

extension Preset {
    /// Early preparation is per appointment. Legacy phones stay on foreground
    /// starts and legacy watches keep their short preparation window.
    static let watchLead: TimeInterval = 90
    static let earlyLead: TimeInterval = 3600
    static let watchAlertLead: TimeInterval = 300
    var watchAlertLeadTime: TimeInterval { prepareEarly == true ? Self.watchAlertLead : 75 }
    var watchEarlyLead: TimeInterval { usesFiveMinuteWatchStandby ? 300 : Self.earlyLead }
    var watchStandbyStart: Date {
        if prepareEarly == true && reserveOnSave == true { return .distantPast }
        return start.addingTimeInterval(-(prepareEarly == true ? watchEarlyLead : Self.watchLead))
    }

    func preparationStart(on device: Mic) -> Date? {
        guard includesRecorder(device), !cancelled, end > start else { return nil }
        if usesCalendarStart { return nil }
        if prepareEarly == true { return watchStandbyStart }
        return device == .watch ? watchStandbyStart : nil
    }

    func watchMayPrepare(at now: Date, in index: LibraryIndex) -> Bool {
        mayPrepare(on: .watch, at: now, in: index)
    }

    func phoneBackupMayRetry(at now: Date, in index: LibraryIndex) -> Bool {
        usesPhoneBackup && mayPrepare(on: .phone, at: now, in: index)
    }

    /// An explicit choice in a new draft, never an automatic takeover.
    /// A saved Watch booking must instead go through normal edit/cancellation.
    mutating func choosePhoneTimer(at now: Date, allowingLongWait: Bool) {
        guard !cancelled, start > now, end > start else { return }
        let extended = start.timeIntervalSince(now) > Self.earlyLead
        guard !extended || allowingLongWait else { return }
        microphones = .phone
        fiveMinuteWatchStandby = nil
        calendarStart = nil
        iPhoneBackup = nil
        prepareEarly = true
        reserveOnSave = extended ? true : nil
    }

    /// A title-only edit can reach an inactive Watch. Keeping its admitted
    /// recorder is safe only for the same times, inputs and preparation consent.
    func keepsReservation(of old: Preset) -> Bool {
        id == old.id && revision > old.revision && !cancelled && !old.cancelled &&
            start == old.start && end == old.end && target == old.target &&
            usesPhoneBackup == old.usesPhoneBackup &&
            usesFiveMinuteWatchStandby == old.usesFiveMinuteWatchStandby &&
            usesCalendarStart == old.usesCalendarStart &&
            (prepareEarly == true) == (old.prepareEarly == true) &&
            (reserveOnSave == true) == (old.reserveOnSave == true)
    }

    func mayPrepare(on device: Mic, at now: Date, in index: LibraryIndex) -> Bool {
        guard !WatchIntentWindow.isRetiredFixture(id),
              let earliest = preparationStart(on: device), earliest.timeIntervalSince(now) <= 0,
              start > now, index.permitsRecorder(for: self, on: device, at: now) else { return false }
        return !index.finished.contains(id) &&
            !index.deleted.contains(id) && index.presets.contains {
                $0.id == id && $0.revision == revision && !$0.cancelled &&
                $0.start == start && $0.end == end && $0.target == target &&
                $0.prepareEarly == prepareEarly && $0.reserveOnSave == reserveOnSave &&
                $0.usesCalendarStart == usesCalendarStart &&
                $0.usesFiveMinuteWatchStandby == usesFiveMinuteWatchStandby &&
                $0.usesPhoneBackup == usesPhoneBackup
            }
    }

    var standbyStart: Date { start.addingTimeInterval(-60) }

    func showCountdown(at now: Date, device: Mic) -> Bool {
        device == .phone && target.includes(.phone) && !cancelled && !usesCalendarStart &&
            start < end && standbyStart.timeIntervalSince(now) <= 0 && now < start
    }
}

/// A device has one actionable reminder and can also have a preparation
/// notice. Neither that notice nor the phone's passive check authorizes audio.
/// A revision identifies the saved schedule, or the precise recording deadline.
struct ReminderAlert: Equatable, Sendable {
    enum Action: String, CaseIterable, Sendable {
        case prepare = "waxjot.prepare"
        case backupCheck = "waxjot.backupCheck"
        case calendarStart = "waxjot.calendarStart"
        case refreshSchedule = "waxjot.refreshSchedule"
        case checkWatch = "waxjot.checkWatch"
        case start = "waxjot.record"
        case extend = "waxjot.extend"

        var informational: Bool { self != .start && self != .extend }
        var category: String { rawValue + ".category" }
        func identifier(_ id: UUID) -> String { rawValue + "." + id.uuidString }
    }

    struct Command: Equatable, Sendable {
        let id: UUID
        let action: Action
        let revision: Date
        // A readiness report can change the advice without editing the
        // appointment. Keep one notification ID and replace its stale text.
        var needs: ScheduledMics? = nil
        // A pending Build 17 notice with the same revision and inputs still
        // has an hour-ahead trigger. Replace it when upgrading the schedule.
        var watchFallback = false
        // Either device is enough. This has different advice from simultaneous recording.
        var phoneBackup = false
        // A failure check or coverage deadline can change without an edit.
        // Distinguish its previous request even after a process restart.
        var checkFire: Date? = nil
        // A synchronized Get ready prompt has one ID on both devices.
        // Other iPhone advice has a distinct purpose and stays separate.
        var watchLocal = false
        var legacyWatchID = false
        var identifier: String {
            watchLocal && !legacyWatchID ? "waxjot.ready." + id.uuidString : action.identifier(id)
        }

        /// A Watch check can coexist with the earlier preparation warning.
        /// A legacy last-second Watch-only schedule keeps it in notices.
        func current(in alerts: [UUID: ReminderAlert], notices: [UUID: ReminderAlert],
                     checks: [UUID: ReminderAlert]) -> ReminderAlert? {
            if action == .backupCheck || action == .calendarStart { return checks[id] }
            if notices[id]?.command.action == action { return notices[id] }
            return alerts[id]
        }
    }

    let command: Command
    private(set) var fire: Date
    let expires: Date
    private let opens: Date
    private var earliestBackupCheck: Date?
    // The command's missing microphone can also be one part of a dual booking.
    private var directWatchPreparation = false
    private static let watchCheckLead: Range<TimeInterval> = 15..<600
    // During a two-device retry, don't repeat the original warning if
    // the newly missing device recovers during the grace period.
    private var newlyMissing: Mic?
    var identifier: String { command.identifier }

    private init(watch plan: Preset, fire: Date) {
        command = Command(id: plan.id, action: .prepare, revision: plan.revision,
                          needs: .watch, watchFallback: plan.prepareEarly == true && plan.reserveOnSave != true,
                          phoneBackup: plan.usesPhoneBackup, checkFire: fire, watchLocal: true)
        self.fire = fire
        opens = fire
        expires = plan.start
    }

    /// Register on the Watch as soon as a booking arrives. Neither a
    /// background refresh nor a reachable iPhone is needed to display it.
    /// Leave the independent missing-audio warning in place until capture.
    static func watchPreparationNotices(in index: LibraryIndex, readyWatch: Preset? = nil,
                                        confirmedWatch: UUID? = nil, readyPhone: Preset? = nil,
                                        keeping current: [UUID: Self] = [:],
                                        previouslyReady: [UUID: Date] = [:], newlyReceived: Set<UUID> = [],
                                        enabled: Bool = true, at now: Date) -> [UUID: Self] {
        guard enabled else { return [:] }
        let captured = Set(index.meetings.map(\.id))
        let plans = index.presets.filter {
            $0.target.includes(.watch) && !$0.cancelled && $0.end > now &&
            $0.end.timeIntervalSince($0.start) > 1 && !WatchIntentWindow.isLocalFixture($0.id) &&
            !index.finished.contains($0.id) && !index.deleted.contains($0.id) &&
            !index.pendingStops.contains($0.id)
        }.sorted { $0.start < $1.start }
        var notices: [UUID: Self] = [:]
        var free = Date.distantPast
        for plan in plans {
            // Avoid a chime inside a prior recording. A successful handoff
            // clears this prompt before the five-second grace period expires.
            defer { free = max(free, plan.end.addingTimeInterval(5)) }
            guard plan.start > now, !captured.contains(plan.id), confirmedWatch != plan.id,
                  !(readyWatch?.id == plan.id && readyWatch?.revision == plan.revision),
                  !(plan.usesPhoneBackup && readyPhone?.id == plan.id && readyPhone?.revision == plan.revision)
            else { continue }
            var deadline = max(plan.start.addingTimeInterval(-plan.watchAlertLeadTime),
                               plan.revision.addingTimeInterval(5), free)
            if let old = current[plan.id], old.command.watchLocal, old.command.revision == plan.revision {
                deadline = max(deadline, old.fire)
            } else if previouslyReady[plan.id] == plan.revision ||
                        (newlyReceived.contains(plan.id) && deadline.timeIntervalSince(now) <= 0) {
                // Keep the original deadline when it's still in the future.
                // Only a late delivery or lost timer may rearm an elapsed one.
                let grace = min(now.addingTimeInterval(5), plan.start.addingTimeInterval(-15))
                if grace > now { deadline = max(deadline, grace) }
            }
            guard plan.start.timeIntervalSince(deadline) >= 15 else { continue }
            notices[plan.id] = Self(watch: plan, fire: deadline)
        }
        return notices
    }

    /// Save one fallback in advance so a skipped background wake still has
    /// a warning. Both microphones share its deadline even if just one
    /// confirms, and a refresh never replays a dismissed notice.
    init?(preparing preset: Preset, phoneReady: Bool = false, watchReady: Bool = false,
          watchFailed: Bool = false, notBefore: Date = .distantPast, afterTimer: Date? = nil) {
        guard !preset.cancelled, preset.end > preset.start else { return nil }
        if preset.usesPhoneBackup && (phoneReady || watchReady) { return nil }
        let backup = preset.usesPhoneBackup && watchFailed
        let phone = backup || (!phoneReady && preset.target.includes(.phone) && preset.prepareEarly == true)
        let watch = !backup && !watchReady && preset.target.includes(.watch)
        guard phone || watch else { return nil }
        let needs: ScheduledMics = phone ? (watch ? .both : .phone) : .watch
        let normal: Date
        let automatic = preset.prepareEarly == true && preset.reserveOnSave != true && preset.target.includes(.watch)
        directWatchPreparation = automatic && preset.microphones == .watch &&
            preset.iPhoneBackup != true && preset.calendarStart != true
        if automatic {
            normal = max(preset.start.addingTimeInterval(preset.usesFiveMinuteWatchStandby ? -120 : -600), notBefore)
        } else if preset.prepareEarly == true {
            guard let window = preset.preparationStart(on: phone ? .phone : .watch) else { return nil }
            // A direct iPhone timer can be interrupted long after the
            // original preparation warning expired, including overnight.
            normal = max(window.addingTimeInterval(5), notBefore)
        } else {
            normal = preset.start.addingTimeInterval(-min(75, Preset.watchLead))
        }
        // When saving inside the last ten minutes, allow the Watch up to
        // 30 seconds to receive the schedule and report readiness.
        let available = preset.start.timeIntervalSince(preset.revision) - 15
        let grace = automatic ? min(30, max(5, available)) : 5
        let afterSave = preset.revision.addingTimeInterval(grace)
        let when = max(normal, afterSave, afterTimer ?? .distantPast)
        guard preset.start.timeIntervalSince(when) >= 15 else { return nil }
        command = Command(id: preset.id, action: .prepare, revision: preset.revision, needs: needs,
                          watchFallback: automatic, phoneBackup: preset.usesPhoneBackup, checkFire: afterTimer)
        fire = when
        opens = when
        expires = preset.start
        if backup {
            // ActivityKit standby and recording must fit strictly inside
            // eight hours. Leave a full second inside the admission boundary.
            earliestBackupCheck = max(preset.start.addingTimeInterval(-BackupHistory.shortcutLead),
                                      preset.end.addingTimeInterval(1 - BackupLifetime.limit))
        }
    }

    /// For last-second Watch-only saves, there may be neither time for an
    /// advance reminder nor a Watch acknowledgement. The iPhone can warn,
    /// but it was never selected to record.
    private init?(unacknowledged preset: Preset) {
        guard preset.target == .watch, !preset.usesPhoneBackup, !preset.acknowledged,
              let start = Self(preset: preset) else { return nil }
        command = Command(id: preset.id, action: .checkWatch, revision: preset.revision)
        fire = start.fire
        opens = start.fire
        expires = start.expires
    }

    static func preparationNotices(_ schedules: [Preset], in index: LibraryIndex,
                                   readyPhone: Preset? = nil, readyWatch: Preset? = nil,
                                   confirmedWatch: UUID? = nil, keeping current: [UUID: Self] = [:],
                                   previouslyReady: [UUID: Date] = [:], approvedFailures: [UUID: Date] = [:],
                                   enabled: Bool = true, at now: Date) -> [UUID: Self] {
        guard enabled else { return [:] }
        var result: [UUID: Self] = [:]
        // A direct timer already occupying the input cannot hand it to the
        // next appointment before its own end. Schedule that fallback now.
        let timers = schedules.filter {
            $0.microphones == .phone && $0.prepareEarly == true && !$0.usesCalendarStart &&
            !$0.cancelled && !index.deleted.contains($0.id) && $0.end.addingTimeInterval(5) > now &&
            (!index.finished.contains($0.id) || $0.end.timeIntervalSince(now) <= 0)
        }.sorted { $0.end < $1.end }
        // The phone's recording index excludes Watch-only appointments.
        // Rebuild that queue for alerts only. Use the Watch's exact command
        // from the first save so an acknowledgment never moves the deadline.
        var watchIndex = index
        watchIndex.presets = schedules
        let captured = Set(index.meetings.map(\.id))
        let primary = watchPreparationNotices(in: watchIndex, readyWatch: readyWatch,
            confirmedWatch: confirmedWatch, readyPhone: readyPhone, keeping: current,
            previouslyReady: previouslyReady, at: now)
        // Retain the earlier phone warning for conflicting schedules or a
        // handoff with insufficient time to respond after the first timer.
        let watchSlots = schedules.filter {
            $0.target.includes(.watch) && !$0.cancelled && !index.deleted.contains($0.id) &&
            (!index.finished.contains($0.id) || $0.end.timeIntervalSince(now) <= 0)
        }.sorted { $0.start < $1.start }
        var watchChecks: [UUID: Date] = [:]
        // In a nonoverlapping queue all earlier slots have ended and nothing
        // later can preempt this pair. Keep the recorder's eligibility checks,
        // but avoid rescanning months of appointments for each reminder.
        // Conflicting or malformed calendars always get the full check.
        let pairs = zip(watchSlots, watchSlots.dropFirst())
        let conflicts = Set(pairs.filter { $0.1.start < $0.0.end }.flatMap { [$0.0.id, $0.1.id] })
        let isolated = watchSlots.allSatisfy { $0.start < $0.end } &&
            conflicts.isEmpty &&
            Set(watchSlots.lazy.map(\.id)).count == watchSlots.count
        var watchQueue = index
        if !isolated { watchQueue.presets = watchSlots }
        for (prior, next) in pairs where next.start > now {
            let check = prior.end.addingTimeInterval(5)
            guard watchCheckLead.contains(next.start.timeIntervalSince(check)) else { continue }
            if isolated { watchQueue.presets = [prior, next] }
            if watchQueue.followingWatchTimer(after: prior.id, endedAt: prior.end, now: prior.end) == next {
                watchChecks[next.id] = check
            }
        }
        for p in schedules where !p.cancelled && p.end > now {
            guard !index.deleted.contains(p.id), !index.finished.contains(p.id),
                  !index.pendingStops.contains(p.id) else { continue }
            let phone = readyPhone?.id == p.id && readyPhone?.revision == p.revision
            let watch = confirmedWatch == p.id || (readyWatch?.id == p.id && readyWatch?.revision == p.revision)
            let delegated = p.usesPhoneBackup && approvedFailures[p.id] == p.revision
            if p.microphones == .watch, !p.usesFiveMinuteWatchStandby, p.reserveOnSave != true,
               !delegated, !WatchIntentWindow.isLocalFixture(p.id) {
                if watch || captured.contains(p.id) || (p.usesPhoneBackup && phone) { continue }
                if !conflicts.contains(p.id), let reminder = primary[p.id] {
                    result[p.id] = reminder
                    continue
                }
            }
            // Only an observed loss of readiness can re-arm an elapsed
            // warning. Brief interruptions get five seconds to recover.
            // Preserve the same deadline on refresh or partial recovery.
            var earliest = Date.distantPast
            var dropped: Mic?
            let canRetry = previouslyReady[p.id] == p.revision && p.start.timeIntervalSince(now) >= 20
            if let old = current[p.id], !old.command.watchLocal, old.command.revision == p.revision,
               old.command.watchFallback || (p.target == .phone && p.prepareEarly == true) {
                earliest = old.fire
                if old.fire > now {
                    dropped = old.newlyMissing
                    if (dropped == .phone && phone) || (dropped == .watch && watch) {
                        earliest = .distantPast
                    }
                } else if canRetry && p.target == .both {
                    if old.command.needs == .phone && !watch { dropped = .watch }
                    if old.command.needs == .watch && !phone { dropped = .phone }
                    if dropped != nil { earliest = now.addingTimeInterval(5) }
                }
            } else if canRetry {
                earliest = now.addingTimeInterval(5)
            }
            var handoff = watchChecks[p.id]
            if p.microphones == .phone, p.prepareEarly == true, !p.usesCalendarStart, p.reserveOnSave != true,
               let prior = timers.last(where: { $0.end < p.start }),
               p.start.timeIntervalSince(prior.end) <= Preset.earlyLead {
                handoff = prior.end.addingTimeInterval(5)
            }
            if let old = current[p.id], !old.command.watchLocal, old.command.checkFire != nil, handoff == nil, !canRetry {
                if p.microphones == .watch, old.command.revision == p.revision, old.fire.timeIntervalSince(now) <= 5 {
                    // A cancellation can land as the handoff warning fires.
                    // Replacing it could miss the last 15-second window.
                    handoff = old.command.checkFire
                } else if old.fire > now { earliest = now.addingTimeInterval(5) }
            }
            var notice = Self(preparing: p, phoneReady: phone, watchReady: watch,
                              watchFailed: approvedFailures[p.id] == p.revision,
                              notBefore: earliest, afterTimer: handoff)
                ?? (watch ? nil : Self(unacknowledged: p))
            if var check = notice?.earliestBackupCheck {
                // The phone can hold only one timer. Let a preceding booking
                // close its recorder before consuming the one-shot check.
                for prior in index.presets where prior.id != p.id && prior.start < p.start &&
                    prior.includesRecorder(.phone) && !prior.cancelled && !index.deleted.contains(prior.id) &&
                    !index.finished.contains(prior.id) {
                    check = max(check, prior.end.addingTimeInterval(5))
                }
                notice?.earliestBackupCheck = check
            }
            if notice?.command.needs == .both { notice?.newlyMissing = dropped }
            if let notice, notice.expires > now { result[p.id] = notice }
        }
        return result
    }

    /// Only explicit Watch failure authorizes a quiet automation check. Anchor
    /// late checks to the original failure so a relaunch never moves the fire
    /// date forward. The ordinary warning stays until either recorder is ready.
    static func backupChecks(for notices: [UUID: Self], failureDates: [UUID: Date] = [:],
                             at now: Date) -> [UUID: Self] {
        var checks: [UUID: Self] = [:]
        for (id, notice) in notices where notice.command.phoneBackup && notice.command.needs == .phone {
            let start = notice.expires
            guard notice.command.action == .prepare, start > now, let failed = failureDates[id],
                  let earliest = notice.earliestBackupCheck, start.timeIntervalSince(earliest) >= 30,
                  failed.timeIntervalSince(notice.command.revision) >= 0, now.timeIntervalSince(failed) >= 0,
                  (30...Preset.earlyLead).contains(start.timeIntervalSince(failed)) else { continue }
            let fire = max(earliest, failed.addingTimeInterval(3))
            checks[id] = Self(backupCheckFor: notice.command, fire: fire, deadline: start)
        }
        return checks
    }

    private init(backupCheckFor notice: Command, fire: Date, deadline: Date) {
        command = Command(id: notice.id, action: .backupCheck, revision: notice.revision, checkFire: fire)
        self.fire = fire
        opens = fire
        expires = deadline
    }

    /// Register the wake and the independent start warning at booking time.
    /// A notification cannot authorize recording or replace the saved plan.
    static func calendarChecks(in index: LibraryIndex, enabled: Bool, at now: Date) -> [UUID: Self] {
        guard enabled else { return [:] }
        var checks: [UUID: Self] = [:]
        for p in index.presets where p.usesCalendarStart && !p.cancelled && p.end > now &&
            now.timeIntervalSince(p.start) < 30 && index.backupHistory?[p.id]?.calendarClaimedAt == nil &&
            !index.finished.contains(p.id) && !index.deleted.contains(p.id) &&
            !index.pendingStops.contains(p.id) && BackupLifetime.fits(until: p.end, from: p.start) {
            checks[p.id] = Self(calendar: p)
        }
        return checks
    }

    private init(calendar plan: Preset) {
        command = Command(id: plan.id, action: .calendarStart, revision: plan.revision)
        fire = plan.start
        opens = plan.start
        expires = min(plan.end, plan.start.addingTimeInterval(30))
    }

    /// Replaced whenever the rolling window advances. Only an unrefreshed
    /// calendar should reach this warning. It has no recording action.
    fileprivate init(coverageEndsBefore first: Self, at now: Date) {
        // The first omitted action can move from Start to Prepare for the
        // same booking. Keep its original deadline stable across rescans
        // even when delivery must move a couple of seconds into the future.
        let deadline = first.fire.addingTimeInterval(-900)
        command = Command(id: first.command.id, action: .refreshSchedule, revision: first.command.revision,
                          checkFire: deadline)
        fire = max(now.addingTimeInterval(2), deadline)
        // A still-pending warning may already be inside its delivery delay.
        // Its original delivery remains valid after a foreground rescan.
        opens = deadline
        expires = first.expires
    }

    /// A late refusal or a long recording can push the automatic attempt
    /// past the usual warning. Give it time to confirm, then warn once if
    /// necessary. Only adjust an unsent request, preserving any existing
    /// warning and keeping the deadline fixed across restarts.
    fileprivate func afterBackupCheck(_ check: Self?, pending: [Command], at now: Date) -> Self {
        var warning = self
        if earliestBackupCheck != nil, let check, check.command.action == .backupCheck,
           check.command.revision == command.revision, check.expires == expires {
            warning.fire = max(fire, min(check.fire.addingTimeInterval(7), expires.addingTimeInterval(-15)))
        } else if command.phoneBackup, command.needs == .phone, fire.timeIntervalSince(now) <= 0,
                  pending.contains(where: {
                      $0.id == command.id && $0.revision == command.revision && $0.phoneBackup &&
                      $0.watchLocal && ($0.checkFire ?? .distantPast) > now
                  }) {
            // If the Watch failed between the usual phone deadline and the
            // coordinated prompt, replace the unsent prompt with phone advice.
            warning.fire = min(now.addingTimeInterval(5), expires.addingTimeInterval(-15))
        } else if command.phoneBackup, command.needs == .watch, fire.timeIntervalSince(now) <= 0,
                  expires.timeIntervalSince(now) >= 20, pending.contains(where: {
                      $0.id == command.id && $0.action == .prepare && $0.revision == command.revision &&
                      $0.phoneBackup && $0.needs == .phone
                  }) {
            // A delayed Watch recovery withdrew the handoff before the
            // postponed phone warning fired. Replace only an unsent warning.
            warning.fire = now.addingTimeInterval(5)
        }
        return warning
    }

    init?(preset: Preset, watchFailed: Bool = false) {
        let duration = preset.end.timeIntervalSince(preset.start)
        guard !preset.cancelled, duration > 1 else { return nil }
        #if os(watchOS)
        if preset.usesPhoneBackup { return nil }
        #endif
        // With backup enabled the iPhone owns the sole start warning. It
        // cannot offer its microphone until the Watch explicitly failed.
        let checkOnly = preset.usesPhoneBackup && !watchFailed
        command = Command(id: preset.id, action: checkOnly ? .checkWatch : .start, revision: preset.revision,
                          phoneBackup: preset.usesPhoneBackup && watchFailed)
        // Give the foreground timer a chance to confirm local audio first.
        fire = preset.start.addingTimeInterval(min(8, duration / 3))
        opens = checkOnly ? fire : preset.start
        expires = preset.end
    }

    init?(recording id: UUID, end: Date, now: Date, phoneBackup: Bool = false) {
        let remaining = end.timeIntervalSince(now)
        guard remaining > 2 else { return nil }
        command = Command(id: id, action: .extend, revision: end, phoneBackup: phoneBackup)
        fire = end.addingTimeInterval(-min(60, remaining / 3))
        opens = fire
        expires = end
    }

    func accepts(_ response: Command, at now: Date) -> Bool {
        if let submitted = response.checkFire, now < submitted { return false }
        return matches(response, at: now) && now.timeIntervalSince(opens) >= 0 && now < expires
    }

    func matches(_ response: Command, at now: Date) -> Bool {
        var expected = command
        // A cold launch loses late delivery and previous readiness times.
        // Keep an existing later local prompt for this same revision, but
        // never accept a tap before the deadline that was actually scheduled.
        if expected.watchLocal, fire.timeIntervalSince(now) <= 0,
           let submitted = response.checkFire, submitted > fire, expires.timeIntervalSince(submitted) >= 15 {
            expected.checkFire = submitted
        }
        // A failure can arrive while the first warning is being delivered.
        // Changing the advice then must not retract the only audible reminder.
        if expected.phoneBackup && expected.action == .prepare && now.timeIntervalSince(fire) >= 0,
           expected.needs == .phone && response.needs == .watch {
            expected.needs = .watch
            if response.watchLocal, let date = response.checkFire, date.timeIntervalSince(now) <= 0,
               expires.timeIntervalSince(date) >= 15 {
                expected.watchLocal = true
                expected.checkFire = date
            }
        }
        // A cold launch loses the previous timer's handoff deadline after
        // cancellation. Keep its pending warning if the regular one has
        // already passed. The entire remaining command must still match.
        if directWatchPreparation, expected.action == .prepare,
           expected.checkFire == nil, fire.timeIntervalSince(now) <= 0,
           let submitted = response.checkFire, submitted.timeIntervalSince(fire) >= 0,
           Self.watchCheckLead.contains(expires.timeIntervalSince(submitted)) {
            expected.checkFire = submitted
        }
        // The preceding recorder may close a moment early. Keep its queued
        // handoff if moving back to the ordinary check would miss it entirely.
        // The same revision and a still-authorized check remain essential.
        if expected.action == .backupCheck, fire.timeIntervalSince(now) <= 0, let submitted = response.checkFire,
           submitted > fire, submitted < expires {
            expected.checkFire = submitted
        }
        return expected == response
    }

    /// Rebuild starts from durable state. An extension requires a live recording
    /// in this process, so it never survives a cold launch as a way to start audio.
    static func reconcile(_ index: LibraryIndex, keeping current: [UUID: Self],
                          approvedFailures: [UUID: Date] = [:], enabled: Bool, at now: Date) -> [UUID: Self] {
        guard enabled else { return [:] }
        var result = current.filter { id, alert in
            alert.command.action == .extend && alert.expires > now &&
            !index.deleted.contains(id) && !index.finished.contains(id)
        }
        for preset in index.presets where preset.end > now {
            guard !index.deleted.contains(preset.id), !index.finished.contains(preset.id) else { continue }
            if preset.cancelled {
                result[preset.id] = nil
            } else if result[preset.id]?.command.action != .extend {
                result[preset.id] = Self(preset: preset, watchFailed: approvedFailures[preset.id] == preset.revision)
            }
        }
        return result
    }
}

/// Reconcile the exact revision of each scheduled notification. A current
/// delivered action should survive a rescan without generating a second alert.
struct ReminderUpdate: Sendable {
    let removePending: [String]
    let removeDelivered: [String]
    let missing: [ReminderAlert]
    let coverageWarning: ReminderAlert?
    /// If every slot is urgent or still in flight, warn only in the app.
    let foregroundCoverageWarning: ReminderAlert?

    init(alerts: [UUID: ReminderAlert], notices: [UUID: ReminderAlert] = [:],
         backupChecks: [UUID: ReminderAlert] = [:], pending: [ReminderAlert.Command],
         delivered: [ReminderAlert.Command], now: Date) {
        // Keep every end warning and the current standby window ahead of a
        // passive check. Don't let far-future bookings evict the one automatic
        // attempt for a meeting whose Watch just reported a failure.
        let warnings = notices.values.map { $0.afterBackupCheck(backupChecks[$0.command.id], pending: pending, at: now) }
        let candidates = (Array(alerts.values) + warnings + backupChecks.values)
            .filter { $0.fire > now && $0.expires > now }
        // iOS can still list a trigger as pending just after its fire date.
        // Keep that opportunity alive and count it until delivery. Expired,
        // cancelled and superseded requests are removed before adding more.
        let inFlight = pending.filter { command in
            guard command.action != .refreshSchedule,
                  let current = command.current(in: alerts, notices: notices, checks: backupChecks),
                  current.fire.timeIntervalSince(now) <= 0, current.expires > now else { return false }
            return current.matches(command, at: now)
        }
        let capacity = max(0, 64 - inFlight.count)
        let horizon = now.addingTimeInterval(Preset.earlyLead)
        enum Priority: Int { case extensionWarning, current, backup, later }
        func priority(_ alert: ReminderAlert) -> Priority {
            if alert.command.action == .extend { return .extensionWarning }
            if alert.command.action == .backupCheck { return .backup }
            if candidates.count <= capacity ||
                alert.fire.timeIntervalSince(horizon) <= 0 ||
                backupChecks[alert.command.id]?.command.action == .backupCheck { return .current }
            return .later
        }
        let ordered = candidates.sorted {
            let a = priority($0), b = priority($1)
            if a != b { return a.rawValue < b.rawValue }
            return $0.fire == $1.fire ? $0.identifier < $1.identifier : $0.fire < $1.fire
        }
        var upcoming = Array(ordered.prefix(capacity))
        var coverage: ReminderAlert?
        var foregroundOnly: ReminderAlert?
        if ordered.count > capacity {
            // A Watch schedule can exhaust either device's reminder queue
            // even without a single Shortcuts action. We may get no refill.
            // Keep an automatic start and its fallback warning together.
            // A start just inside the hour can have its warning outside
            // the hour. Admit them together at the first member's priority.
            let paired = Set(ordered.filter {
                $0.command.action == .calendarStart ||
                    ($0.command.watchLocal && alerts[$0.command.id]?.command.action == .start)
            }.map { $0.command.id })
            var pairs = Dictionary(grouping: ordered.filter { paired.contains($0.command.id) },
                                   by: { $0.command.id })
            upcoming.removeAll(keepingCapacity: true)
            var uncovered: ReminderAlert?
            for alert in ordered {
                let id = alert.command.id
                let group: [ReminderAlert]
                if paired.contains(id) {
                    guard let pair = pairs.removeValue(forKey: id) else { continue }
                    group = pair
                } else {
                    group = [alert]
                }
                // Only a later reminder can give up its slot to a warning.
                // Protect current warnings, extensions and approved backups.
                let limit = priority(alert) == .later ? max(0, capacity - 1) : capacity
                if upcoming.count + group.count <= limit {
                    upcoming.append(contentsOf: group)
                } else if alert.fire < (uncovered?.fire ?? .distantFuture) {
                    uncovered = alert
                }
            }
            if let uncovered {
                let warning = ReminderAlert(coverageEndsBefore: uncovered, at: now)
                if upcoming.count < capacity && warning.fire < warning.expires {
                    coverage = warning
                    upcoming.append(warning)
                } else {
                    foregroundOnly = warning
                }
            }
        }
        coverageWarning = coverage
        foregroundCoverageWarning = foregroundOnly
        let selected = Set(upcoming.map(\.identifier))
        var present = Set<String>()
        func obsolete(_ command: ReminderAlert.Command, delivered: Bool) -> String? {
            let identifier = command.identifier
            let current = command.action == .refreshSchedule ? coverage :
                command.current(in: alerts, notices: notices, checks: backupChecks)
            guard let alert = current, alert.expires > now else { return identifier }
            if !delivered && alert.fire > now && !selected.contains(identifier) { return identifier }
            var actual = command
            // The trigger migration only matters before delivery. A reminder
            // already shown for these same devices mustn't sound again.
            if delivered {
                actual.watchFallback = alert.command.watchFallback
                // A receipt can arrive after the phone already displayed
                // the original advice. Do not sound it a second time just
                // because the Watch now owns the first reminder.
                if actual.action == .prepare, !actual.watchLocal, actual.needs == .watch,
                   actual.checkFire == nil, alert.command.checkFire != nil {
                    actual.checkFire = alert.command.checkFire
                }
            }
            guard alert.matches(actual, at: now) else { return identifier }
            present.insert(alert.identifier)
            return nil
        }
        removePending = pending.compactMap { obsolete($0, delivered: false) }
        removeDelivered = delivered.compactMap { obsolete($0, delivered: true) }
        missing = upcoming.filter { !present.contains($0.identifier) }
    }
}

/// A notification response can arrive before the scene reaches the foreground.
/// Never replay an old response after a later unlock, even if the meeting is still in progress.
struct ReminderResponseGate {
    typealias Command = ReminderAlert.Command
    private var pending: (command: Command, deadline: ContinuousClock.Instant)?
    private var handled: [UUID: Command] = [:]

    mutating func receive(_ command: Command, now: ContinuousClock.Instant = .now) {
        guard !command.action.informational, !command.phoneBackup,
              handled[command.id] != command, pending?.command != command else { return }
        pending = (command, now.advanced(by: .seconds(10)))
    }

    mutating func cancel(_ id: UUID) {
        if pending?.command.id == id { pending = nil }
    }

    mutating func take(from alerts: [UUID: ReminderAlert], active: Bool,
                       at date: Date = .now, now: ContinuousClock.Instant = .now) -> Command? {
        guard let request = pending else { return nil }
        let command = request.command
        guard now < request.deadline, alerts[command.id]?.accepts(command, at: date) == true else {
            pending = nil
            return nil
        }
        guard active else { return nil }
        handled = handled.filter { alerts[$0.key] != nil }
        handled[command.id] = command
        pending = nil
        return command
    }
}
