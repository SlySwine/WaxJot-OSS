import ActivityKit
import AppIntents
import Foundation
#if WAXJOT_WATCH_INTENT
import UIKit
#endif

/// A notification can trigger this action, but it can't identify a meeting
/// or grant permission. The store checks the current schedule and opt-in.
struct PrepareWaxJotBackupIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Prepare WaxJot backup"
    static let description: IntentDescription? = IntentDescription(
        "Prepare the iPhone microphone for an upcoming recording you enabled in WaxJot.",
        resultValueName: "Backup status"
    )
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let supportedModes: IntentModes = .background
    @available(iOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try Task.checkCancellation()
        // A single timestamp distinguishes an action that entered the app
        // from a notification with no invocation. Never used for admission.
        UserDefaults.standard.set(Date(), forKey: BackupProbe.lastInvocationKey)
        return .result(value: await PhoneRuntime.store.prepareFromShortcut())
    }
}

/// Only the Shortcuts microphone path needs this activity. The ordinary
/// recorder must not be affected by an old activity's dismissal.
@MainActor
final class PhoneBackupActivity {
    static let shared = PhoneBackupActivity()
    private typealias Backup = Activity<WaxJotBackupAttributes>
    private typealias Status = WaxJotBackupAttributes.ContentState

    private let authorization = ActivityAuthorizationInfo()
    private var current: (id: UUID, start: Date, activity: Backup, lifetime: BackupLifetime)?
    private var stateTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var lastContent: ActivityContent<Status>?

    private init() {}

    /// A relaunched process has no surviving recorder to attach to.
    func cleanupOrphans() {
        for activity in Backup.activities where activity.id != current?.activity.id {
            #if WAXJOT_WATCH_INTENT
            // A Watch test can span an iPhone process relaunch.
            if WatchIntentActivity.restore(activity) { continue }
            #endif
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func prepare(_ plan: Preset) async -> Bool {
        let now = Date()
        let lead = plan.start.timeIntervalSince(now)
        // The Live Activity's eight-hour lifetime includes microphone standby.
        let permitted = (plan.usesPhoneBackup && lead > 0 && lead <= Preset.earlyLead) ||
            (plan.usesCalendarStart && (0..<30).contains(-lead))
        guard !Task.isCancelled, !plan.cancelled, permitted, plan.end.timeIntervalSince(plan.start) > 0,
              BackupLifetime.fits(until: plan.end, from: now),
              authorization.areActivitiesEnabled else { return false }
        if let current { return current.start == plan.start && allowsExtension(id: plan.id, until: plan.end) }
        let state = Status(phase: .preparing, accentRGB: PhoneRuntime.store.accent.readable.rgb)
        let content = ActivityContent(state: state, staleDate: standbyDeadline(start: max(now, plan.start), end: plan.end))
        let lifetime = BackupLifetime(requestedAt: now, instant: .now)
        guard let activity = try? Backup.request(attributes: WaxJotBackupAttributes(), content: content) else {
            return false
        }
        guard !Task.isCancelled, activity.activityState == .active, authorization.areActivitiesEnabled else {
            await activity.end(nil, dismissalPolicy: .immediate)
            return false
        }
        current = (plan.id, plan.start, activity, lifetime)
        lastContent = content
        observe(activity)
        return true
    }

    func isActive(id: UUID) -> Bool {
        guard let current, current.id == id, authorization.areActivitiesEnabled else { return false }
        // Stale content still has a visible Live Activity.
        let state = current.activity.activityState
        return state == .active || state == .stale
    }

    func allowsExtension(id: UUID, until end: Date) -> Bool {
        guard let current, isActive(id: id) else { return false }
        return current.lifetime.allows(until: end, at: .now, instant: .now)
    }

    private func standbyDeadline(start: Date, end: Date) -> Date {
        // Allow a brief interval for the recorder to confirm the first bytes.
        min(start.addingTimeInterval(10), end)
    }

    func update(id: UUID, recording: Bool, paused: Bool, end: Date) {
        guard let current, current.id == id else { return }
        let activity = current.activity
        guard isActive(id: id) else { return lost(activity) }
        let phase: Status.Phase
        if paused { phase = .paused }
        else if recording { phase = .recording }
        else if PhoneRuntime.store.missingBackupSignal { phase = .noSignal }
        else { phase = .standby }
        let state = Status(phase: phase, accentRGB: PhoneRuntime.store.accent.readable.rgb)
        let deadline = phase == .standby ? standbyDeadline(start: current.start, end: end) : end
        guard lastContent?.state != state || lastContent?.staleDate != deadline else { return }
        let content = ActivityContent(state: state, staleDate: deadline)
        lastContent = content
        let previous = updateTask
        updateTask = Task {
            await previous?.value
            guard !Task.isCancelled, self.current?.activity.id == activity.id else { return }
            await activity.update(content)
        }
    }

    func end(id: UUID) {
        guard let current, current.id == id else { return }
        self.current = nil
        lastContent = nil
        stateTask?.cancel()
        permissionTask?.cancel()
        updateTask?.cancel()
        stateTask = nil
        permissionTask = nil
        updateTask = nil
        Task { await current.activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func observe(_ activity: Backup) {
        stateTask = Task {
            let states = activity.activityStateUpdates
            guard let current, isActive(id: current.id) else { return lost(activity) }
            for await state in states {
                guard !Task.isCancelled else { return }
                if state != .active && state != .stale { return lost(activity) }
            }
            if !Task.isCancelled { lost(activity) }
        }
        permissionTask = Task {
            let changes = authorization.activityEnablementUpdates
            guard authorization.areActivitiesEnabled else { return lost(activity) }
            for await enabled in changes {
                guard !Task.isCancelled else { return }
                if !enabled { return lost(activity) }
            }
        }
    }

    private func lost(_ activity: Backup) {
        guard let current, current.activity.id == activity.id else { return }
        end(id: current.id)
        PhoneRuntime.store.backupActivityLost(id: current.id)
    }
}

#if WAXJOT_WATCH_INTENT
/// An iPhone activity for a single Watch experiment. It cannot confirm
/// mirroring, microphone access or capture on the Watch.
@MainActor
enum WatchIntentActivity {
    private typealias Trial = Activity<WaxJotBackupAttributes>
    private static let key = "waxjot.watchIntent.activity"
    private static var expiry: Task<Void, Never>?

    // Link the exact booking revision to ActivityKit's ID locally. The
    // activity sent to the Lock Screen contains only a phase and color.
    private struct Receipt: Codable {
        let activityID: String
        let planID: UUID
        let revision: Date
        let start: Date
        let end: Date
    }

    private static var receipt: Receipt? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: data)
    }

    static func begin(_ plan: Preset) async -> Bool {
        guard plan.usesFiveMinuteWatchStandby, !plan.cancelled,
              plan.end == plan.start.addingTimeInterval(12), plan.start > .now,
              BackupLifetime.fits(until: plan.end, from: .now) else { return false }
        await end()
        // SwiftUI can deliver onAppear just before the scene becomes active.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while UIApplication.shared.applicationState != .active && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              plan.start > .now, ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        let state = WaxJotBackupAttributes.ContentState(phase: .watchTrial,
                                                       accentRGB: PhoneRuntime.store.accent.readable.rgb)
        let content = ActivityContent(state: state, staleDate: plan.end)
        guard let activity = try? Trial.request(attributes: WaxJotBackupAttributes(), content: content) else {
            return false
        }
        let trial = Receipt(activityID: activity.id, planID: plan.id, revision: plan.revision,
                            start: plan.start, end: plan.end)
        guard !Task.isCancelled, activity.activityState == .active,
              let data = try? JSONEncoder().encode(trial) else {
            await activity.end(nil, dismissalPolicy: .immediate)
            return false
        }
        UserDefaults.standard.set(data, forKey: key)
        dismissAtEnd(activity, plan.end)
        return true
    }

    static func current(_ plan: Preset) -> Bool {
        guard plan.usesFiveMinuteWatchStandby, !plan.cancelled,
              let trial = receipt, trial.planID == plan.id, trial.revision == plan.revision,
              trial.start == plan.start, trial.end == plan.end, plan.end > .now,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        return Trial.activities.contains {
            $0.id == trial.activityID && $0.activityState == .active &&
                $0.content.state.phase == .watchTrial && $0.content.staleDate == plan.end
        }
    }

    fileprivate static func restore(_ activity: Activity<WaxJotBackupAttributes>) -> Bool {
        guard activity.content.state.phase == .watchTrial, let trial = receipt,
              activity.id == trial.activityID, activity.content.staleDate == trial.end,
              trial.end > .now else { return false }
        dismissAtEnd(activity, trial.end)
        return true
    }

    private static func dismissAtEnd(_ activity: Trial, _ end: Date) {
        expiry?.cancel()
        // iOS can suspend this task. staleDate covers the interval before
        // we get execution time again, including after process eviction.
        expiry = Task {
            let delay = max(0, end.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, receipt?.activityID == activity.id else { return }
            UserDefaults.standard.removeObject(forKey: key)
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    static func end() async {
        expiry?.cancel()
        expiry = nil
        UserDefaults.standard.removeObject(forKey: key)
        for activity in Trial.activities where activity.content.state.phase == .watchTrial {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
