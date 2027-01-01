import Foundation

#if !os(watchOS)
/// A one-shot setup check carries no appointment or audio authorization.
/// Suppress even repeated Shortcuts invocations until the check expires.
struct BackupProbe: Codable, Equatable, Sendable {
    static let requestID = "waxjot.probe.shortcut"
    static let lastInvocationKey = "waxjot.shortcut.lastInvocation"
    let fire: Date
    // Cleanup can complete after a new setup check has already been booked.
    var notificationID: String { Self.requestID + "." + String(fire.timeIntervalSinceReferenceDate.bitPattern) }
    private(set) var received: Date? = nil
    var expires: Date { fire.addingTimeInterval(60) }

    func blocksRecording(at now: Date) -> Bool { now < expires }

    mutating func observeAction(at now: Date) {
        if received == nil && now.timeIntervalSince(fire) >= 0 && now < expires {
            received = now
        }
    }
}

extension LibraryIndex {
    func allowsBackupProbe(at now: Date) -> Bool {
        let appointments = presets.filter {
            !$0.cancelled && $0.end > now && !deleted.contains($0.id) && !finished.contains($0.id)
        }
        // Leave the notification slots available for the schedule. Don't
        // test during another meeting or its upcoming preparation window.
        return appointments.count < 20 && !appointments.contains {
            $0.start.timeIntervalSince(now) < Preset.earlyLead + 120 || $0.reserveOnSave == true
        }
    }
}
#endif

/// Reasons emitted only after a concrete Watch microphone or timer failure.
/// A missing, late or generic negative reply is never a reason.
enum WatchStandbyFailure: String, Codable, Sendable {
    case timerRefused, microphoneDenied, interrupted, lowStorage, inputUnavailable
}

/// Stored with the appointment, containing no titles, audio or transcript.
/// Readiness and failure are mutually exclusive. Only failure is durable
/// authority for a pre-approved iPhone timer, never a way to start manually.
struct BackupHistory: Codable, Equatable, Sendable {
    static let shortcutLead: TimeInterval = 15 * 60
    fileprivate static let reportAge: ClosedRange<TimeInterval> = -3...10
    enum Event: String, Codable, Sendable {
        case scheduled, delivered, watchReady, watchUnavailable, watchFailed
        case phoneReady, phoneReleased, phoneUnavailable, microphoneDenied, shortcutUnavailable
        case phoneRecording, watchRecording, phoneSaved, watchSaved, interrupted, watchResumed
    }
    struct Entry: Codable, Equatable, Sendable {
        let at: Date
        let event: Event
        var reason: WatchStandbyFailure? = nil
    }
    let revision: Date
    private(set) var entries: [Entry] = []
    private(set) var lastReport: Date?
    private(set) var failure: Entry?
    /// The Watch's most recent refusal time, distinct from the first
    /// receipt on iPhone and from a later status with no decision.
    private var failureSent: Date?
    private(set) var claimedFailure: Date?
    /// First matching action received, even if iOS subsequently refuses
    /// microphone access. This timestamp grants no recording authority.
    fileprivate(set) var calendarActionAt: Date?
    /// A direct calendar appointment has no Watch decision. Persist its
    /// single attempt even if iOS kills the process before the first byte.
    fileprivate(set) var calendarClaimedAt: Date?
    private(set) var hasWatchAudio = false

    /// Build 21 saved the first receipt and the latest report, which could
    /// be a generic status. A recovery that could supersede that refusal
    /// must withdraw the handoff. A new refusal restores exact ordering.
    private var earliestRefusal: Date? {
        guard let failure else { return nil }
        return failureSent ?? max(failure.at.addingTimeInterval(-Self.reportAge.upperBound),
                                  revision.addingTimeInterval(Self.reportAge.lowerBound))
    }

    var canClaim: Bool {
        guard let failure else { return false }
        return failure.at != claimedFailure
    }

    mutating func claim() {
        claimedFailure = failure?.at
    }

    mutating func add(_ entry: Entry) {
        if entry.event == .watchRecording || entry.event == .watchSaved {
            hasWatchAudio = true
            failure = nil
            failureSent = nil
        }
        if entries.last?.event == entry.event && entries.last?.reason == entry.reason { return }
        entries.append(entry)
        if entries.count > 20 { entries.removeFirst(entries.count - 20) }
    }

    mutating func report(ready: Bool, reason: WatchStandbyFailure?, sent: Date, now: Date) -> Bool {
        guard !hasWatchAudio, !(ready && reason != nil) else { return false }
        if let lastReport, !(sent > lastReport) {
            if ready { return invalidateFailure(sent: sent, now: now) }
            // A reordered refusal can supersede an older recovery only
            // for an existing handoff. It cannot start or renew one.
            guard reason != nil, let earliestRefusal, sent > earliestRefusal else { return false }
            self.failureSent = sent
            return true
        }
        lastReport = sent
        if ready {
            failure = nil
            failureSent = nil
            add(Entry(at: now, event: .watchReady))
        } else if let reason {
            failureSent = sent
            // A reconnect can repeat a previously reported failure. Keep the
            // first receipt time so the quiet check never keeps sliding.
            if failure == nil {
                let entry = Entry(at: now, event: .watchFailed, reason: reason)
                failure = entry
                add(entry)
            }
        } else if entries.last?.event == .watchReady {
            add(Entry(at: now, event: .watchUnavailable))
        }
        return true
    }

    mutating func invalidateFailure(sent: Date, now: Date) -> Bool {
        // A more recent generic status can invalidate readiness, but cannot
        // outrank a recovery that supersedes the last explicit refusal.
        guard let earliestRefusal, sent > earliestRefusal else { return false }
        lastReport = max(lastReport ?? sent, sent)
        failure = nil
        failureSent = nil
        add(.init(at: now, event: .watchUnavailable))
        return true
    }
}

extension LibraryIndex {
    func followingPhoneTimer(after id: UUID, endedAt end: Date, now: Date) -> Preset? {
        followingTimer(on: .phone, after: id, endedAt: end, now: now)
    }

    func followingWatchTimer(after id: UUID, endedAt end: Date, now: Date) -> Preset? {
        followingTimer(on: .watch, after: id, endedAt: end, now: now)
    }

    /// Continue only a direct, previously prepared timer on the same device.
    /// A conflicting reservation or an unexpected end breaks the chain.
    private func followingTimer(on device: Mic, after id: UUID, endedAt end: Date, now: Date) -> Preset? {
        let source: ScheduledMics = device == .watch ? .watch : .phone
        guard (0..<30).contains(now.timeIntervalSince(end)), !pendingStops.contains(id),
              let first = presets.first(where: { $0.id == id }), first.end == end,
              !first.cancelled, !deleted.contains(id), first.microphones == source,
              first.prepareEarly == true, first.calendarStart != true, first.iPhoneBackup != true,
              device == .phone || first.reserveOnSave != true
        else { return nil }
        let upcoming = presets.filter {
            $0.id != id && !$0.cancelled && $0.end > now && $0.includesRecorder(device) &&
            !deleted.contains($0.id) && !finished.contains($0.id)
        }
        guard let next = upcoming.min(by: { $0.start < $1.start }),
              next.microphones == source, next.prepareEarly == true, next.calendarStart != true,
              next.reserveOnSave != true, next.iPhoneBackup != true, next.revision < next.start,
              next.start > now, next.end > next.start, next.start.timeIntervalSince(end) <= Preset.earlyLead,
              !pendingStops.contains(next.id), !meetings.contains(where: { $0.id == next.id }),
              !upcoming.contains(where: { $0.id != next.id && $0.start < next.end }),
              next.mayPrepare(on: device, at: now, in: self) else { return nil }
        return next
    }

    mutating func noteCalendarAction(for plan: Preset, at now: Date) {
        guard dueCalendarStart(at: now) == plan else { return }
        var history = backupHistory?[plan.id] ?? BackupHistory(revision: plan.revision)
        guard history.revision == plan.revision, history.calendarActionAt == nil else { return }
        history.calendarActionAt = now
        if backupHistory == nil { backupHistory = [:] }
        backupHistory?[plan.id] = history
    }

    mutating func noteBackup(_ event: BackupHistory.Event, for id: UUID, at date: Date = .now) {
        guard let plan = presets.first(where: { $0.id == id && !$0.cancelled && ($0.usesPhoneBackup || $0.usesCalendarStart) }),
              !deleted.contains(id) else { return }
        var history = backupHistory?[id] ?? BackupHistory(revision: plan.revision)
        guard history.revision == plan.revision else { return }
        history.add(.init(at: date, event: event))
        if backupHistory == nil { backupHistory = [:] }
        backupHistory?[id] = history
    }

    @discardableResult
    mutating func applyStandbyReport(_ report: PeerEvent, at now: Date) -> Bool {
        if case let .standbyUpdate(id, revision, sent, reason) = report {
            if now.timeIntervalSince(sent) > BackupHistory.reportAge.upperBound {
                // A delayed recovery proves a refusal was superseded. It
                // cannot prove that the Watch is *still* ready.
                guard reason == nil, acceptsStandbyReport(id, revision: revision, at: now),
                      var history = backupHistory?[id],
                      history.revision == revision,
                      history.invalidateFailure(sent: sent, now: now) else { return false }
                backupHistory?[id] = history
                return true
            }
            return applyStandbyReport(.prepared(id, revision, reason == nil, sent, failure: reason), at: now)
        }
        guard case let .prepared(id, revision, ready, sent, reason) = report,
              BackupHistory.reportAge.contains(now.timeIntervalSince(sent)),
              sent.timeIntervalSince(revision) >= BackupHistory.reportAge.lowerBound,
              acceptsStandbyReport(id, revision: revision, at: now) else { return false }
        var history = backupHistory?[id] ?? BackupHistory(revision: revision)
        guard history.revision == revision,
              history.report(ready: ready, reason: reason, sent: sent, now: now) else { return false }
        if backupHistory == nil { backupHistory = [:] }
        backupHistory?[id] = history
        return true
    }

    private func acceptsStandbyReport(_ id: UUID, revision: Date, at now: Date) -> Bool {
        guard !pendingStops.contains(id),
              let plan = presets.first(where: { $0.id == id && $0.revision == revision && $0.usesPhoneBackup }),
              plan.watchMayPrepare(at: now, in: self) else { return false }
        return !meetings.contains { $0.id == id }
    }

    func watchFailure(for plan: Preset, at now: Date) -> BackupHistory.Entry? {
        guard plan.usesPhoneBackup, !plan.cancelled, plan.end > now,
              !finished.contains(plan.id), !deleted.contains(plan.id), !pendingStops.contains(plan.id),
              !meetings.contains(where: { $0.id == plan.id }),
              let history = backupHistory?[plan.id], history.revision == plan.revision, !history.hasWatchAudio,
              let failure = history.failure, failure.event == .watchFailed, failure.reason != nil,
              now.timeIntervalSince(failure.at) >= 0, plan.start > failure.at,
              plan.start.timeIntervalSince(failure.at) <= Preset.earlyLead,
              presets.contains(where: { $0.id == plan.id && $0.revision == plan.revision &&
                  !$0.cancelled && $0.usesPhoneBackup && $0.start == plan.start && $0.end == plan.end })
        else { return nil }
        return failure
    }

    func permitsRecorder(for plan: Preset, on device: Mic, at now: Date) -> Bool {
        plan.target.includes(device) || (device == .phone && watchFailure(for: plan, at: now) != nil)
    }

    /// A Shortcut receives neither a meeting ID nor a time. Two short bookings
    /// may share a preparation window. Take the earlier one only when no other
    /// phone booking is due before it ends. Ties and overlaps stay ineligible.
    func nextShortcutBackup(at now: Date) -> Preset? {
        let candidates = presets.filter {
            $0.usesPhoneBackup && backupHistory?[$0.id]?.canClaim == true &&
            $0.start.timeIntervalSince(now) <= BackupHistory.shortcutLead &&
            BackupLifetime.fits(until: $0.end, from: now) && $0.mayPrepare(on: .phone, at: now, in: self)
        }
        guard let backup = candidates.min(by: { $0.start < $1.start }),
              !presets.contains(where: {
                  $0.id != backup.id && !$0.cancelled && !finished.contains($0.id) &&
                  !deleted.contains($0.id) && $0.end > now && $0.start < backup.end &&
                  $0.includesRecorder(.phone)
              }) else { return nil }
        return backup
    }

    /// A Shortcut is a wake signal, not a meeting ID. Select only an explicitly
    /// enabled, currently due iPhone booking. A second conflicting booking,
    /// even one with a prior claim, makes the choice ambiguous.
    func dueCalendarStart(at now: Date) -> Preset? {
        guard let plan = presets.first(where: { $0.usesCalendarStart && !$0.cancelled &&
            $0.start.timeIntervalSince(now) <= 0 && $0.end > now && !finished.contains($0.id) &&
            !deleted.contains($0.id) }),
            plan.start > plan.revision, BackupLifetime.fits(until: plan.end, from: plan.start),
            !pendingStops.contains(plan.id), !meetings.contains(where: { $0.id == plan.id }),
            backupHistory?[plan.id]?.calendarClaimedAt == nil,
            Admission.canStart(plan, at: now, index: self, automatic: true, device: .phone),
            !presets.contains(where: { $0.id != plan.id && !$0.cancelled && !finished.contains($0.id) &&
                !deleted.contains($0.id) && $0.includesRecorder(.phone) && $0.end > now && $0.start < plan.end })
        else { return nil }
        return plan
    }

    /// A dismissed or interrupted Live Activity must not restart itself.
    /// Manual recovery is still available. A new decision after Watch
    /// recovery or a new appointment revision may grant a new claim.
    mutating func claimShortcut(for plan: Preset, at now: Date) -> Bool {
        if plan.usesCalendarStart {
            guard dueCalendarStart(at: now) == plan else { return false }
            var history = backupHistory?[plan.id] ?? BackupHistory(revision: plan.revision)
            guard history.revision == plan.revision else { return false }
            history.calendarClaimedAt = now
            if backupHistory == nil { backupHistory = [:] }
            backupHistory?[plan.id] = history
            return true
        }
        guard let current = nextShortcutBackup(at: now),
              current.id == plan.id, current.revision == plan.revision else { return false }
        backupHistory?[plan.id]?.claim()
        return true
    }
}
