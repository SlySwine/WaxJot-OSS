import Foundation
import UserNotifications
#if os(watchOS)
import Combine
import WatchKit
#endif

/// Use the same notification and timing for the setup check and the
/// scheduled handoff. Neither notification itself authorizes a microphone.
enum BackupCheckNotification {
    static func request(id: String, eligibleAt: Date, content: UNMutableNotificationContent) -> UNNotificationRequest {
        content.title = "WaxJot backup check"
        // Use ordinary delivery, without a sound, time-sensitive privileges
        // or a meeting title. A calendar event fires at its own start.
        content.interruptionLevel = .active
        content.sound = nil
        // A fractional-second trigger can arrive on the previous second.
        // Keep the strict admission checks and target just inside the window.
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, eligibleAt.timeIntervalSinceNow + 1), repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}

/// Only a scheduled Watch preparation prompt and the wearer's explicit
/// preview use this policy. Automation, start and end notices keep their
/// existing priority. A standard build never asks for an extra privilege.
private enum WatchReminderSignal {
    static let previewPrefix = "waxjot.watch.reminder.preview."

    /// The Watch may not expose every individual setting. The settings
    /// screen and the test must agree. Never override an explicit refusal.
    static func allowsPreview(alert: UNNotificationSetting, sound: UNNotificationSetting,
                              scheduled: UNNotificationSetting) -> Bool {
        alert != .disabled && sound != .disabled && scheduled != .enabled
    }

    static func level(allowed: Bool) -> UNNotificationInterruptionLevel {
        #if WAXJOT_TIME_SENSITIVE
        if allowed { return .timeSensitive }
        #endif
        return .active
    }
}

private extension ReminderAlert.Action {
    // Foreground buttons run on the device where tapped. A mirrored
    // iPhone backup alert cannot control that recorder from the Watch.
    var phoneCategory: String? {
        self == .start || self == .extend ? rawValue + ".phone.category" : nil
    }
}

private extension ReminderAlert {
    // Notification buttons belong to a category. Keep phone-only and
    // already-issued notices on the existing button-free category.
    static let prepareWatchCategory = "waxjot.prepare.watch.category"
    static let prepareOpenAction = "waxjot.open"
    // The same reminder may come from either device. Keep its action and
    // timing separate from older notices and iPhone-only backup advice.
    static let localWatchCategory = "waxjot.prepare.localWatch.category"
    static let localWatchAction = "waxjot.prepare.localWatch.open"

    var request: UNNotificationRequest { notification(timeSensitive: false) }

    func notification(timeSensitive: Bool) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = command.action.category
        if command.phoneBackup, let category = command.action.phoneCategory {
            content.categoryIdentifier = category
        }
        content.userInfo = [
            "id": command.id.uuidString,
            "revision": command.revision.timeIntervalSinceReferenceDate
        ]
        switch command.action {
        case .prepare:
            let needs = command.needs ?? .watch
            if needs.includes(.watch) { content.categoryIdentifier = Self.prepareWatchCategory }
            content.userInfo["needs"] = needs.rawValue
            if let deadline = command.checkFire {
                content.userInfo["checkFire"] = deadline.timeIntervalSinceReferenceDate
            }
            if command.watchFallback { content.userInfo["watchFallback"] = true }
            if command.phoneBackup { content.userInfo["phoneBackup"] = true }
            switch needs {
            case .phone:
                content.title = command.phoneBackup ? "Check iPhone backup" :
                    (command.watchFallback ? "iPhone standby unconfirmed" : "Check iPhone standby")
                content.body = "Open WaxJot on your iPhone. Wait for Ready before locking it."
            case .watch:
                if command.watchLocal {
                    content.categoryIdentifier = Self.localWatchCategory
                    content.interruptionLevel = WatchReminderSignal.level(allowed: timeSensitive)
                    content.title = "Scheduled for \(expires.formatted(date: .omitted, time: .shortened))"
                    content.body = "On your Watch, tap Get ready or open WaxJot. Lower your wrist when Ready appears."
                } else {
                    content.title = command.watchFallback ? "Watch standby unconfirmed" : "Check Watch standby"
                    content.body = "Open WaxJot on your Watch. Wait for Ready before lowering your wrist."
                }
            case .both:
                content.title = command.watchFallback ? "Standby unconfirmed on both devices" : "Check iPhone and Watch standby"
                content.body = "Open WaxJot on your iPhone and Watch. Wait for Ready on each device."
            }
            content.sound = .default
        case .backupCheck:
            content.body = "Watch standby failed. Checking iPhone backup."
            content.userInfo["checkFire"] = fire.timeIntervalSinceReferenceDate
            return BackupCheckNotification.request(id: identifier, eligibleAt: fire, content: content)
        case .calendarStart:
            // Preserve the exact title used by the existing iOS automation.
            content.title = "WaxJot backup check"
            content.body = "Checking a scheduled iPhone recording."
            content.interruptionLevel = .active
            content.sound = nil
        case .refreshSchedule:
            content.title = "Refresh upcoming reminders"
            #if os(watchOS)
            content.body = "Some later reminders are still waiting. Open WaxJot on your Watch to refresh them."
            #else
            content.body = "Some later reminders are still waiting. Open WaxJot on your iPhone to refresh them."
            #endif
            if let deadline = command.checkFire {
                content.userInfo["checkFire"] = deadline.timeIntervalSinceReferenceDate
            }
            content.sound = .default
        case .checkWatch:
            content.title = "Watch recording unconfirmed"
            content.body = "Check WaxJot on your Watch. If it’s idle, tap Record meeting or start manually."
            content.sound = .default
        case .start:
            content.title = "Recording unconfirmed"
            #if os(watchOS)
            content.body = "Check your Watch. If it’s idle and everyone agrees, choose Start recording."
            #else
            content.body = command.phoneBackup
                ? "Check WaxJot on your iPhone. If it’s idle and everyone agrees, open the meeting in Schedule to record."
                : "Check your iPhone. If it’s idle and everyone agrees, choose Start recording."
            #endif
            content.sound = .default
        case .extend:
            // Don't add a notification tone to the audio being recorded.
            content.title = "Recording ends soon"
            content.body = command.phoneBackup
                ? "Open WaxJot on your iPhone and tap +15m to extend the recording."
                : "Choose Extend to record for 15 more minutes."
        }
        // A fractional trigger can arrive in the preceding second. Keep
        // the calendar wake just inside the window and reject early runs.
        let offset = command.action == .calendarStart || command.watchLocal ? 1.0 : 0.0
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, fire.timeIntervalSinceNow + offset), repeats: false
        )
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }
}

/// Owns local alerts only. Never uses delivery, a generic open, or a dismissal
/// as consent to record. RecorderStore rechecks the actual meeting at start.
@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Reminders()

    var onStart: ((UUID) -> Void)?
    var onExtend: ((UUID) -> Void)?
    var onPrepareOpen: ((UUID, Date) -> Void)?
    var onWarning: ((String) -> Void)?
    #if !os(watchOS)
    var currentProbeID: (() -> String?)?
    #endif

    private typealias Action = ReminderAlert.Action
    private typealias Command = ReminderAlert.Command
    private let center = UNUserNotificationCenter.current()
    private let delivery = Delivery()
    private var alerts: [UUID: ReminderAlert] = [:]
    private(set) var notices: [UUID: ReminderAlert] = [:]
    private var backupChecks: [UUID: ReminderAlert] = [:]
    private var coverageWarning: ReminderAlert?
    private var warnedAboutCoverage = false
    private var readyRevisions: [UUID: Date] = [:]
    #if os(watchOS)
    private var watchRevisions: [UUID: Date] = [:]
    enum WatchAccess {
        case undetermined, enabled, quiet, disabled

        init(_ settings: UNNotificationSettings) {
            switch settings.authorizationStatus {
            case .notDetermined: self = .undetermined
            case .authorized:
                self = WatchReminderSignal.allowsPreview(alert: settings.alertSetting, sound: settings.soundSetting,
                                                        scheduled: settings.scheduledDeliverySetting) ? .enabled : .quiet
            case .provisional: self = .quiet
            default: self = .disabled
            }
        }
    }
    @Published private(set) var watchAccess: WatchAccess?
    #endif
    private var foreground = false
    private var ready = false
    private var responses = ReminderResponseGate()
    private var alarm: Task<Void, Never>?
    private var warned: Command?
    private var asking = false
    private var updating = false
    private var dirty = false

    override init() {
        super.init()
        center.delegate = self
    }

    /// System notification calls can wait on another process. Only this
    /// worker touches pending and delivered requests. No system wait can
    /// hold up closing the microphone or committing a finished meeting.
    private actor Delivery {
        private var registered = false
        private var timeSensitiveAllowed = false

        func snapshot() async -> (pending: [Command], delivered: [Command], count: Int, previews: [String]) {
            let center = UNUserNotificationCenter.current()
            if !registered {
                var categories = Action.allCases.map { action in
                    let buttons: [UNNotificationAction] = action.informational ? [] : [
                        UNNotificationAction(
                            identifier: action.rawValue,
                            title: action == .start ? "Start recording" : "Extend 15 min",
                            options: [.foreground, .authenticationRequired]
                        )
                    ]
                    return UNNotificationCategory(
                        identifier: action.category, actions: buttons, intentIdentifiers: [], options: []
                    )
                }
                // On a mirrored alert the foreground action opens WaxJot
                // where tapped. Normal scene activation rechecks the schedule.
                let open = UNNotificationAction(identifier: ReminderAlert.prepareOpenAction, title: "Open WaxJot",
                                                options: [.foreground, .authenticationRequired])
                categories.append(UNNotificationCategory(identifier: ReminderAlert.prepareWatchCategory,
                    actions: [open], intentIdentifiers: [], options: []))
                let prepare = UNNotificationAction(identifier: ReminderAlert.localWatchAction, title: "Get ready",
                                                   options: [.foreground, .authenticationRequired])
                categories.append(UNNotificationCategory(identifier: ReminderAlert.localWatchCategory,
                    actions: [prepare], intentIdentifiers: [], options: []))
                for category in Action.allCases.compactMap(\.phoneCategory) {
                    categories.append(UNNotificationCategory(identifier: category, actions: [],
                                                             intentIdentifiers: [], options: []))
                }
                center.setNotificationCategories(Set(categories))
                registered = true
            }
            let requests = await center.pendingNotificationRequests()
            let pending = requests.compactMap(Reminders.parse)
            let previews = requests.count == pending.count ? [] : requests.compactMap {
                $0.identifier.hasPrefix(WatchReminderSignal.previewPrefix) ? $0.identifier : nil
            }
            let delivered = await center.deliveredNotifications().compactMap { notification -> Command? in
                guard let command = Reminders.parse(notification.request) else { return nil }
                #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
                AlertCheckTrace.mark(command, "firstSeenDelivered", deliveredAt: notification.date)
                #endif
                return command
            }
            #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
            for command in pending { AlertCheckTrace.mark(command, "pending") }
            #endif
            return (pending, delivered, requests.count, previews)
        }

        func previewOptions(current: String?) async -> (result: AlertTest?, timeSensitive: Bool) {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized,
                  WatchReminderSignal.allowsPreview(alert: settings.alertSetting, sound: settings.soundSetting,
                                                    scheduled: settings.scheduledDeliverySetting) else {
                return (.disabled, false)
            }
            let pending = await center.pendingNotificationRequests()
            if let current, pending.contains(where: { $0.identifier == current }) { return (.pending, false) }
            guard pending.count < 64 else { return (.full, false) }
            return (nil, settings.timeSensitiveSetting == .enabled)
        }

        func addPreview(_ id: String, timeSensitive: Bool) async -> AlertTest {
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = "WaxJot reminder test"
            content.body = "This is a test. No meeting was scheduled."
            content.sound = .default
            content.interruptionLevel = WatchReminderSignal.level(allowed: timeSensitive)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 30, repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                let requests = await center.pendingNotificationRequests()
                return requests.contains(where: { $0.identifier == id }) ? .queued : .failed
            } catch { return .failed }
        }

        func remove(pending: [String], delivered: [String]) {
            let center = UNUserNotificationCenter.current()
            if !pending.isEmpty { center.removePendingNotificationRequests(withIdentifiers: pending) }
            if !delivered.isEmpty { center.removeDeliveredNotifications(withIdentifiers: delivered) }
        }

        func authorized(for alerts: [ReminderAlert]) async -> Bool {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
            for alert in alerts { AlertCheckTrace.settings(alert.command, settings) }
            #endif
            let status = settings.authorizationStatus
            timeSensitiveAllowed = status == .authorized && settings.timeSensitiveSetting == .enabled
            return status == .authorized || status == .provisional
        }

        func add(_ alert: ReminderAlert) async throws -> Bool {
            guard alert.fire > Date(), alert.expires.timeIntervalSinceNow > 1 else { return false }
            try await UNUserNotificationCenter.current().add(alert.notification(timeSensitive: timeSensitiveAllowed))
            #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
            if AlertCheckTrace.matches(alert.command) {
                AlertCheckTrace.mark(alert.command, "added")
                let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
                let found = requests.contains { Reminders.parse($0) == alert.command }
                AlertCheckTrace.mark(alert.command, found ? "readback" : "absent")
            }
            #endif
            return true
        }
    }

    /// Call at store initialization, foreground changes, and schedule or mode changes.
    /// Hydrate action validation synchronously, before any notification center await.
    func reconcile(_ index: LibraryIndex, active: Bool, enabled: Bool, watchSchedules schedules: [Preset] = [],
                   readyWatch: Preset? = nil, confirmedWatch: UUID? = nil, readyPhone: Preset? = nil,
                   automaticBackupChecks: Bool = false, approvedFailures: [UUID: Date] = [:],
                   failureDates: [UUID: Date] = [:]) {
        let now = Date()
        let desired = ReminderAlert.reconcile(index, keeping: alerts, approvedFailures: approvedFailures,
                                              enabled: enabled, at: now)
        #if os(watchOS)
        // New bookings can arrive after their normal notification time.
        // Loading saved bookings at launch mustn't replay a dismissed alert.
        var arrivals = Set<UUID>()
        var revisions: [UUID: Date] = [:]
        for plan in index.presets where !plan.cancelled && plan.end > now {
            if ready && watchRevisions[plan.id] != plan.revision { arrivals.insert(plan.id) }
            revisions[plan.id] = plan.revision
        }
        watchRevisions = revisions
        let desiredNotices = ReminderAlert.watchPreparationNotices(in: index, readyWatch: readyWatch,
            confirmedWatch: confirmedWatch, readyPhone: readyPhone, keeping: notices,
            previouslyReady: readyRevisions, newlyReceived: arrivals, enabled: enabled, at: now)
        let desiredChecks: [UUID: ReminderAlert] = [:]
        #else
        let desiredNotices = ReminderAlert.preparationNotices(schedules, in: index,
            readyPhone: readyPhone, readyWatch: readyWatch, confirmedWatch: confirmedWatch,
            keeping: notices, previouslyReady: readyRevisions, approvedFailures: approvedFailures,
            enabled: enabled, at: now)
        var desiredChecks = automaticBackupChecks ? ReminderAlert.backupChecks(for: desiredNotices,
            failureDates: failureDates, at: now) : [:]
        desiredChecks.merge(ReminderAlert.calendarChecks(in: index,
            enabled: enabled && automaticBackupChecks, at: now)) { current, _ in current }
        #endif
        readyRevisions.removeAll(keepingCapacity: true)
        if enabled {
            if let readyPhone { readyRevisions[readyPhone.id] = readyPhone.revision }
            if let readyWatch { readyRevisions[readyWatch.id] = readyWatch.revision }
        }
        let refresh = !ready || desired != alerts || desiredNotices != notices ||
            desiredChecks != backupChecks || (active && !foreground)
        #if os(watchOS)
        // Read without prompting on foreground entry, including after a
        // change in Settings. No polling while idle or recording.
        if active && !foreground && !asking {
            Task { [weak self] in
                guard let self else { return }
                let settings = await center.notificationSettings()
                if !asking { watchAccess = WatchAccess(settings) }
            }
        }
        #endif
        ready = true
        foreground = active
        alerts = desired
        notices = desiredNotices
        backupChecks = desiredChecks
        if refresh {
            synchronize()
            scheduleWarning()
        }
        if !active {
            alarm?.cancel()
            warnedAboutCoverage = false
        }
        dispatchIfReady()
    }

    enum AlertTest {
        case queued, pending, disabled, full, failed, canceled

        var instructions: String {
            switch self {
            case .queued: return "Queued for 30 seconds from now. Return to the clock with the Crown."
            case .pending: return "One test is already queued. Return to the clock."
            case .disabled: return "Allow alerts and sound for WaxJot first."
            case .full: return "Reminders are full. No test was added."
            case .failed: return "Couldn’t queue the test. Try again later."
            case .canceled: return "Test canceled for recording."
            }
        }
    }

    /// Local to the Watch. No booking, recording action, permission prompt or
    /// participant information. Never replace a scheduled meeting for a test.
    private var previewRequest: (id: String, reply: CheckedContinuation<AlertTest, Never>)?
    private var previewID: String?
    private var removePreview: String?
    private var canRestorePreview = true

    func cancelWatchAlertTest() {
        guard previewRequest != nil || previewID != nil else { return }
        previewRequest?.reply.resume(returning: .canceled)
        previewRequest = nil
        guard let previewID else { return }
        self.previewID = nil
        removePreview = previewID
        runWriter()
    }

    func tryWatchAlert() async -> AlertTest {
        guard previewRequest == nil else { return .pending }
        // Removal is asynchronous even after the service call returns. A
        // canceled attempt must never share its identifier with its retry.
        let id = WatchReminderSignal.previewPrefix + UUID().uuidString
        return await withCheckedContinuation { reply in
            previewRequest = (id, reply)
            runWriter()
        }
    }

    private func submitPreview() async {
        guard let request = previewRequest else { return }
        let options = await delivery.previewOptions(current: previewID)
        guard previewRequest?.id == request.id, !dirty else { return }
        let result: AlertTest
        if let immediate = options.result {
            result = immediate
        } else {
            // Invalidate foreground presentation immediately on cancellation.
            // The writer will remove the request after the add finishes.
            canRestorePreview = false
            previewID = request.id
            result = await delivery.addPreview(request.id, timeSensitive: options.timeSensitive)
            guard previewRequest?.id == request.id else { return }
            if result != .queued { previewID = nil }
        }
        previewRequest = nil
        request.reply.resume(returning: result)
    }

    /// Only explicit setup or saving a schedule is allowed to prompt.
    func requestPermission() {
        guard !asking else { return }
        asking = true
        Task { [weak self] in
            guard let self else { return }
            defer { asking = false }
            do {
                if await center.notificationSettings().authorizationStatus == .notDetermined {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                }
                let settings = await center.notificationSettings()
                #if os(watchOS)
                watchAccess = WatchAccess(settings)
                #endif
                switch settings.authorizationStatus {
                case .authorized:
                    if settings.alertSetting == .disabled {
                        onWarning?("Alerts are off. Check WaxJot notification settings.")
                    }
                case .provisional:
                    onWarning?("Reminders appear quietly in Notification Center.")
                default:
                    onWarning?("Reminders are off. Allow notifications for WaxJot in Settings.")
                }
                synchronize()
            } catch {
                onWarning?("Couldn’t enable reminders. Check notification settings for WaxJot.")
            }
        }
    }

    func schedule(_ preset: Preset) {
        prime(preset)
        requestPermission()
    }

    func prime(_ preset: Preset) {
        guard let alert = ReminderAlert(preset: preset), alert.expires > Date() else {
            cancel(preset.id)
            return
        }
        if let current = alerts[preset.id] {
            guard current.command.action == .start || current.command.action == .checkWatch,
                  current.command.revision < preset.revision else { return }
        }
        replace(preset.id, with: alert)
    }

    func started(_ id: UUID, end: Date) {
        if let current = alerts[id], current.command.action == .extend, current.expires == end { return }
        replace(id, with: ReminderAlert(recording: id, end: end, now: .now,
                                        phoneBackup: alerts[id]?.command.phoneBackup == true))
    }

    func cancel(_ id: UUID) { replace(id, with: nil) }
    func finished(_ id: UUID) { cancel(id) }

    private func replace(_ id: UUID, with alert: ReminderAlert?) {
        responses.cancel(id)
        // A readiness update only affects the passive notice. A confirmed
        // start, cancellation or Stop also removes any pending preparation.
        let removeNotice = (notices[id] != nil || backupChecks[id] != nil) &&
            (alert == nil || alert?.command.action == .extend ||
             (notices[id] ?? backupChecks[id])?.command.revision != alert?.command.revision)
        // A manual recording never had a scheduled notification. Invalidate
        // pending actions immediately and skip a redundant system round trip.
        guard alerts[id] != alert || removeNotice else { return }
        alerts[id] = alert
        if removeNotice {
            notices[id] = nil
            backupChecks[id] = nil
        }
        synchronize()
        scheduleWarning()
    }

    /// One writer. An add can complete after cancellation. Always rescan after
    /// an intervening change, and preserve a still-valid delivered action.
    private func synchronize() {
        dirty = true
        runWriter()
    }

    private func runWriter() {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            while true {
                if let id = removePreview {
                    removePreview = nil
                    await delivery.remove(pending: [id], delivered: [])
                } else if dirty {
                    dirty = false
                    await syncOnce()
                } else if previewRequest != nil {
                    await submitPreview()
                } else { return }
            }
        }
    }

    /// Keep a WatchConnectivity delivery alive briefly while its notification
    /// writes drain. Never wait here on a foreground action or audio callback.
    /// Back off while the system service is busy, then yield to suspension.
    func flushPending() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        var delay = Duration.milliseconds(10)
        // A successful add may still be missing from the system queue.
        // Re-read once, even if the original writer already returned. The
        // planner preserves delivered reminders and excludes elapsed ones.
        for pass in 0...1 {
            if pass == 1 {
                guard !Task.isCancelled, ContinuousClock.now < deadline, ready,
                      notices.values.contains(where: { $0.command.watchLocal && $0.fire > Date() }) else { return }
                synchronize()
            }
            while updating && !Task.isCancelled {
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard remaining > .zero else { return }
                do { try await Task.sleep(for: min(delay, remaining)) }
                catch { return }
                delay = min(delay * 2, .milliseconds(160))
            }
        }
    }

    private func syncOnce() async {
        let snapshot = await delivery.snapshot()
        guard !dirty else { return }
        let plan = ReminderUpdate(alerts: alerts, notices: notices, backupChecks: backupChecks,
                                  pending: snapshot.pending, delivered: snapshot.delivered, now: .now)
        coverageWarning = plan.coverageWarning
        if plan.foregroundCoverageWarning == nil {
            warnedAboutCoverage = false
        } else if foreground && !warnedAboutCoverage {
            warnedAboutCoverage = true
            onWarning?("Some reminders couldn’t be scheduled. Check upcoming recordings and reopen WaxJot after your next meeting.")
        }
        let authorized = plan.missing.isEmpty ? false : await delivery.authorized(for: plan.missing)
        guard !dirty else { return }
        // Adding a request with the same identifier replaces it. Removing
        // it first is asynchronous and can erase its replacement instead.
        // Cancellations and revocations still remove the old request.
        let obsolete = Set(plan.removePending)
        let replacing = authorized ? obsolete.intersection(plan.missing.map(\.identifier)) : []
        var remove = plan.removePending.filter { !replacing.contains($0) }
        // Count the preview in the existing scan, never in the planner's
        // allowance. A new real appointment always gets the last slot.
        // Restore a pending test once on launch. A stale scan after a
        // cancellation must not bring the old ID back or hide its retry.
        if canRestorePreview {
            canRestorePreview = false
            previewID = snapshot.previews.first
        }
        if let id = previewID, !snapshot.previews.contains(id) { previewID = nil }
        for id in snapshot.previews where id != previewID {
            remove.append(id)
            if id == removePreview { removePreview = nil }
        }
        if let id = previewID, authorized,
           snapshot.count - remove.count - replacing.count + plan.missing.count > 64 {
            remove.append(id)
            previewID = nil
        }
        #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
        for command in snapshot.pending where remove.contains(command.identifier) {
            AlertCheckTrace.mark(command, "removed")
        }
        #endif
        if !remove.isEmpty || !plan.removeDelivered.isEmpty {
            await delivery.remove(pending: remove, delivered: plan.removeDelivered)
        }
        guard authorized else { return }
        for alert in plan.missing {
            guard !dirty else { return }
            do {
                if try await delivery.add(alert) { continue }
            } catch {
                #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
                AlertCheckTrace.mark(alert.command, "error", code: (error as NSError).code)
                #endif
                if !dirty { onWarning?("Couldn’t schedule a reminder. Check WaxJot notification settings.") }
            }
            // A rejected or expired replacement must not leave its previous
            // revision live. A concurrent edit gets a fresh reconciliation.
            if !dirty, replacing.contains(alert.identifier) {
                await delivery.remove(pending: [alert.identifier], delivered: [])
            }
        }
    }

    /// Notification permission, Focus and wrist position all affect delivery.
    /// A single foreground cue also works if notifications were declined.
    private func scheduleWarning() {
        alarm?.cancel()
        guard foreground, let alert = alerts.values.first(where: { $0.command.action == .extend }),
              warned != alert.command else { return }
        alarm = Task { [weak self] in
            do {
                while alert.fire > Date() {
                    try await Task.sleep(for: .seconds(min(86_400, max(0.01, alert.fire.timeIntervalSinceNow))))
                }
            } catch { return }
            guard let self, !Task.isCancelled, self.foreground,
                  self.alerts[alert.command.id] == alert, alert.expires > Date(),
                  self.warned != alert.command else { return }
            self.warned = alert.command
            #if os(watchOS)
            WKInterfaceDevice.current().play(.notification)
            #endif
            self.onWarning?("Recording ends soon. Choose Extend for 15 more minutes.")
        }
    }

    nonisolated private static func parse(_ request: UNNotificationRequest) -> Command? {
        let info = request.content.userInfo
        let category = request.content.categoryIdentifier
        let localWatch = category == ReminderAlert.localWatchCategory
        let action = (localWatch || category == ReminderAlert.prepareWatchCategory) ? Action.prepare :
            Action.allCases.first { $0.category == category || $0.phoneCategory == category }
        guard let text = info["id"] as? String, let id = UUID(uuidString: text),
              let revision = info["revision"] as? Double, revision.isFinite,
              let action else { return nil }
        var command = Command(id: id, action: action, revision: Date(timeIntervalSinceReferenceDate: revision))
        if category == action.phoneCategory {
            command.phoneBackup = true
        } else if action == .prepare {
            // Older notifications only ever instructed the Watch.
            command.needs = (info["needs"] as? String).flatMap(ScheduledMics.init(rawValue:)) ?? .watch
            command.watchFallback = info["watchFallback"] as? Bool == true
            command.phoneBackup = info["phoneBackup"] as? Bool == true
            command.watchLocal = localWatch
            // Retain the actual ID of a pre-coordination Watch reminder
            // for removal. It cannot validate as the new action.
            command.legacyWatchID = localWatch && request.identifier == action.identifier(id)
            if let fire = info["checkFire"] as? Double, fire.isFinite {
                command.checkFire = Date(timeIntervalSinceReferenceDate: fire)
            }
        } else if action == .backupCheck || action == .refreshSchedule,
                  let fire = info["checkFire"] as? Double, fire.isFinite {
            command.checkFire = Date(timeIntervalSinceReferenceDate: fire)
        }
        return request.identifier == command.identifier ? command : nil
    }

    // UIKit can commit a foreground transition in the completion block. The
    // async delegate bridge may resume it on a worker, even for ignored taps.
    // Extract values on the incoming queue and finish every path on main.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let command = Self.parse(notification.request)
        #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
        if let command { AlertCheckTrace.mark(command, "willPresent", deliveredAt: notification.date) }
        #endif
        let identifier = notification.request.identifier
        DispatchQueue.main.async { [weak self] in
            if command == nil, identifier.hasPrefix(WatchReminderSignal.previewPrefix) {
                completionHandler(self?.previewID == identifier ? [.banner, .list, .sound] : [])
                return
            }
            #if !os(watchOS)
            if command == nil, self?.currentProbeID?() == identifier {
                completionHandler([.list])
                return
            }
            #endif
            guard let command, self?.isCurrent(command) == true else { completionHandler([]); return }
            if command.action == .backupCheck || command.action == .calendarStart {
                completionHandler([.list])
                return
            }
            completionHandler(command.action == .extend ? [.banner, .list] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let command = Self.parse(response.notification.request)
        let action = response.actionIdentifier
        #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
        if let command {
            let stage = action == ReminderAlert.localWatchAction ? "button" :
                (action == UNNotificationDefaultActionIdentifier ? "response" : "otherResponse")
            AlertCheckTrace.mark(command, stage, deliveredAt: response.notification.date)
        }
        #endif
        DispatchQueue.main.async { [weak self] in
            defer { completionHandler() }
            guard let command else { return }
            if command.watchLocal {
                guard action == UNNotificationDefaultActionIdentifier || action == ReminderAlert.localWatchAction,
                      let self, self.isCurrent(command) else { return }
                #if os(watchOS)
                // Scene activation already checks the Watch calendar.
                // Only an active banner tap needs a fresh check here.
                guard self.foreground else { return }
                #endif
                // The iPhone can receive this before its scene is active.
                // Show the scheduled meeting without issuing Start or Extend.
                self.onPrepareOpen?(command.id, command.revision)
                return
            }
            if command.action == .refreshSchedule {
                // The app may already be active. Refresh only the queue.
                if action == UNNotificationDefaultActionIdentifier, self?.isCurrent(command) == true {
                    self?.synchronize()
                }
                return
            }
            // An informational tap may show the schedule, never start or extend.
            if command.action == .prepare || command.action == .checkWatch ||
                command.action == .start,
               action == UNNotificationDefaultActionIdentifier || action == ReminderAlert.prepareOpenAction {
                self?.onPrepareOpen?(command.id, command.revision)
                return
            }
            guard !command.action.informational, action == command.action.rawValue else { return }
            self?.receive(command)
        }
    }

    private func isCurrent(_ command: Command) -> Bool {
        let current = command.action == .refreshSchedule ? coverageWarning :
            command.current(in: alerts, notices: notices, checks: backupChecks)
        return ready && current?.accepts(command, at: .now) == true
    }

    private func receive(_ command: Command) {
        responses.receive(command)
        dispatchIfReady()
    }

    private func dispatchIfReady() {
        guard ready, let command = responses.take(from: alerts, active: foreground) else { return }
        switch command.action {
        case .prepare, .checkWatch, .backupCheck, .calendarStart, .refreshSchedule: return
        case .start: onStart?(command.id)
        case .extend: onExtend?(command.id)
        }
    }
}
