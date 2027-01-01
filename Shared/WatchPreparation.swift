import Foundation

#if WAXJOT_DELAY_LAB || WAXJOT_WATCH_INTENT
enum WatchTrialKeys {
    static let prefix = "waxjot.intent44."
    static let failure = "waxjot.trial44.failure"
}
#endif

/// watchOS holds one refresh request. Its callback is an opportunity to
/// recheck the local schedule, never permission to use the microphone.
struct WatchPreparation {
    static let identifier = "waxjot.prepare"
    struct Wake: Equatable, Sendable {
        let id: UUID
        let revision: Date
        let date: Date
    }
    private var requested: Wake?
    private var attempted = [UUID: Date]()
    // Keep the regular attempt spent. Only an already due Watch refresh
    // can carry a clean handoff failure through its own delivery drain.
    private var handoffRetry: (plan: Preset, delivered: Bool)?
    // Keep just the last spent slot across cold launches. These markers
    // can suppress a duplicate refresh, never a recorder claim or a delivery.
    private struct SpentRefresh: Codable, Equatable {
        let id: UUID? // Earlier builds stored only the three dates.
        let start: Date
        let revision: Date
        let consumedAt: Date

        func matches(_ plan: Preset) -> Bool {
            (id == nil || id == plan.id) && plan.start == start && plan.revision == revision
        }
    }
    private static let refreshKey = "waxjot.spentWatchRefresh"
    private var spentRefresh: SpentRefresh? {
        didSet {
            #if os(watchOS)
            if oldValue != spentRefresh { UserDefaults.standard.set(savedRefresh, forKey: Self.refreshKey) }
            #endif
        }
    }
    var savedRefresh: Data? { spentRefresh.flatMap { try? JSONEncoder().encode($0) } }

    init() {
        #if os(watchOS)
        self.init(restoring: UserDefaults.standard.data(forKey: Self.refreshKey))
        #else
        self.init(restoring: nil)
        #endif
    }

    init(restoring data: Data?) {
        spentRefresh = data.flatMap { try? JSONDecoder().decode(SpentRefresh.self, from: $0) }
    }

    private func included(_ plan: Preset, in index: LibraryIndex, excluding suppressed: Set<UUID>,
                          at now: Date) -> Bool {
        !plan.cancelled && plan.target.includes(.watch) && plan.end > now && plan.end > plan.start &&
            !suppressed.contains(plan.id) && !index.finished.contains(plan.id) && !index.deleted.contains(plan.id) &&
            !WatchIntentWindow.isRetiredFixture(plan.id)
    }

    // Preserve input order for ties. Never skip a busy or attempted first
    // slot to claim a later meeting.
    private func firstAppointment(in index: LibraryIndex, excluding suppressed: Set<UUID>,
                                  at now: Date) -> Preset? {
        var first: Preset?
        for item in index.presets where included(item, in: index, excluding: suppressed, at: now) {
            if let first, item.start.timeIntervalSince(first.start) >= 0 { continue }
            first = item
        }
        return first
    }

    private func appointments(in index: LibraryIndex, excluding suppressed: Set<UUID>,
                              at now: Date) -> [Preset] {
        index.presets.filter {
            included($0, in: index, excluding: suppressed, at: now)
        }.sorted { $0.start < $1.start }
    }

    private func eligible(_ plan: Preset, in index: LibraryIndex, at now: Date) -> Bool {
        // A relaunch loses attempted but the phone may already have the
        // delegated timer. Only a foreground retry or an edit should reclaim it.
        plan.prepareEarly == true && !hasAttempted(plan) && index.watchFailure(for: plan, at: now) == nil
    }

    func hasAttempted(_ plan: Preset) -> Bool { attempted[plan.id] == plan.revision }

    /// A new request supersedes the old one. If a meeting was cancelled
    /// without a replacement, a previously submitted wake simply does nothing.
    mutating func request(in index: LibraryIndex, excluding suppressed: Set<UUID> = [],
                          occupiedUntil: Date? = nil, finishing held: Preset? = nil,
                          at now: Date) -> Wake? {
        let soon = now.addingTimeInterval(2)
        var available = max(soon, occupiedUntil ?? soon)
        // Most calendar deliveries have no previous attempt to reconcile.
        // If the very first slot qualifies, no other slot can delay it.
        if attempted.isEmpty, spentRefresh == nil, handoffRetry == nil,
           let first = firstAppointment(in: index, excluding: suppressed, at: now),
           first.start > available, eligible(first, in: index, at: now) {
            return reserveWake(for: first, available: available, soon: soon)
        }
        let meetings = appointments(in: index, excluding: suppressed, at: now)
        if !attempted.isEmpty {
            let remaining = Set(meetings.lazy.map(\.id))
            attempted = attempted.filter { remaining.contains($0.key) }
        }
        if let spent = spentRefresh, spent.consumedAt > now || !meetings.contains(where: spent.matches) {
            spentRefresh = nil
        }
        if let retry = handoffRetry {
            if (occupiedUntil ?? now).timeIntervalSince(now) <= 0,
               canRetry(retry.plan, in: index, meetings: meetings, at: now) {
                if !retry.delivered { return nil } // Do not replace the submitted wake.
            } else {
                handoffRetry = nil
            }
        }
        for plan in meetings {
            // Another meeting may never generate a Stop (e.g. refused mic).
            // Queue the next eligible wake without preempting that meeting.
            if spentRefresh?.matches(plan) != true, eligible(plan, in: index, at: now), plan.start > available {
                return reserveWake(for: plan, available: available, soon: soon)
            }
            available = max(available, plan.end)
        }
        // A hardware timer can write and close its file while the process
        // sleeps. Use the one refresh slot only if no next preparation or
        // deferred handoff needs it. The current timer must really be held.
        if let held, held.end == occupiedUntil, hasAttempted(held),
           meetings.contains(held), !index.pendingStops.contains(held.id),
           !WatchIntentWindow.isLocalFixture(held.id) {
            let wake = Wake(id: held.id, revision: held.revision, date: held.end.addingTimeInterval(3))
            guard requested != wake else { return nil }
            requested = wake
            return wake
        }
        requested = nil
        return nil
    }

    private mutating func reserveWake(for plan: Preset, available: Date, soon: Date) -> Wake? {
        let date = max(plan.start.addingTimeInterval(-plan.watchEarlyLead), available)
        // Do not postpone an outstanding refresh on every new message.
        if let requested, requested.id == plan.id, requested.revision == plan.revision,
           requested.date == date || (date == soon && requested.date.timeIntervalSince(soon) <= 0) {
            return nil
        }
        let wake = Wake(id: plan.id, revision: plan.revision, date: date)
        requested = wake
        return wake
    }

    mutating func rejected(_ wake: Wake) {
        if requested == wake {
            requested = nil
            if handoffRetry?.delivered == false { handoffRetry = nil }
        }
    }

    /// A refresh can expire while the Watch waits for an outstanding edit.
    /// Spend this revision's wake only, preserving the opportunity to prepare
    /// on a later delivery. Use the saved calendar even after a cold launch.
    @discardableResult
    mutating func consumed(in index: LibraryIndex, excluding suppressed: Set<UUID> = [],
                           occupiedUntil: Date? = nil, at now: Date) -> Preset? {
        let submitted = requested
        requested = nil
        if let retry = handoffRetry, !retry.delivered {
            handoffRetry = nil
            let plan = retry.plan
            guard let submitted, submitted.id == plan.id, submitted.revision == plan.revision,
                  submitted.date.timeIntervalSince(now) <= 0, (occupiedUntil ?? now).timeIntervalSince(now) <= 0,
                  canRetry(plan, in: index, meetings: appointments(in: index, excluding: suppressed, at: now),
                           at: now) else { return nil }
            spentRefresh = SpentRefresh(id: plan.id, start: plan.start, revision: plan.revision, consumedAt: now)
            handoffRetry = (plan, true)
            return plan
        }
        // The current recording can run beyond its original calendar end.
        // In that case defer the next wake until the recorder is free.
        if let occupiedUntil, occupiedUntil > now { return nil }
        guard let due = candidate(in: index, excluding: suppressed, at: now) else { return nil }
        if let submitted, submitted.id != due.id || submitted.revision != due.revision { return nil }
        spentRefresh = SpentRefresh(id: due.id, start: due.start, revision: due.revision, consumedAt: now)
        return nil
    }

    /// Only the handoff caller knows that recorder creation failed before
    /// setting a timer, without an interruption, route loss or saved media.
    mutating func deferFailedHandoff(_ plan: Preset, at now: Date) {
        guard hasAttempted(plan), let requested, requested.id == plan.id,
              requested.revision == plan.revision, requested.date.timeIntervalSince(now) <= 0,
              plan.microphones == .watch, plan.prepareEarly == true, plan.reserveOnSave != true,
              plan.iPhoneBackup != true, plan.calendarStart != true, !plan.cancelled,
              plan.start > now, plan.start.timeIntervalSince(now) <= plan.watchEarlyLead else { return }
        handoffRetry = (plan, false)
    }

    private func canRetry(_ plan: Preset, in index: LibraryIndex, meetings: [Preset], at now: Date) -> Bool {
        hasAttempted(plan) && meetings.first == plan && plan.watchMayPrepare(at: now, in: index) &&
        !index.pendingStops.contains(plan.id) && !index.meetings.contains { $0.id == plan.id } &&
        !meetings.dropFirst().contains { $0.start < plan.end }
    }

    // A foreground attempt supersedes the deferred one, even if permission
    // is refused. It can also interrupt an in-flight inbox drain.
    mutating func enteredForeground() {
        handoffRetry = nil
    }

    mutating func markAttempted(_ plan: Preset) {
        handoffRetry = nil
        attempted[plan.id] = plan.revision
    }

    /// An earlier booking or manual recording borrowed the microphone.
    /// Only the displaced reservation may be requested again. A denied
    /// session, interruption or stale revision must keep its retry guard.
    mutating func releaseForPreemption(_ plan: Preset) {
        if attempted[plan.id] == plan.revision { attempted[plan.id] = nil }
        if spentRefresh?.matches(plan) == true { spentRefresh = nil }
    }

    /// No retry loop after a declined session. Opening the app can still
    /// prepare normally. Even extended standby never starts in the background
    /// more than an hour in advance.
    func candidate(in index: LibraryIndex, excluding suppressed: Set<UUID> = [],
                   at now: Date) -> Preset? {
        guard let plan = firstAppointment(in: index, excluding: suppressed, at: now),
              eligible(plan, in: index, at: now),
              plan.start.timeIntervalSince(now) <= plan.watchEarlyLead,
              plan.watchMayPrepare(at: now, in: index) else { return nil }
        return plan
    }

    #if WAXJOT_FOREGROUND_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
    /// This control is allowed to consume only its own current, eligible slot.
    mutating func claimForegroundTrial(_ plan: Preset, active: Bool, in index: LibraryIndex,
                                       excluding suppressed: Set<UUID>, at now: Date) -> Preset? {
        guard WatchIntentWindow.scenePermitsTrial(active: active),
              WatchIntentWindow.permits(plan, in: index, at: now),
              candidate(in: index, excluding: suppressed, at: now) == plan else { return nil }
        return claim(in: index, excluding: suppressed, at: now)
    }
    #endif

    mutating func claim(in index: LibraryIndex, excluding suppressed: Set<UUID> = [],
                        at now: Date, retry: Preset? = nil, afterDrain expected: Preset? = nil) -> Preset? {
        // A callback that arrived during the last check can update, remove
        // or reorder appointments. Never spend a different slot's claim.
        func matches(_ plan: Preset) -> Bool {
            guard let expected else { return true }
            return expected.id == plan.id && expected.revision == plan.revision &&
                expected.start == plan.start && expected.end == plan.end
        }
        if let retry {
            guard matches(retry), let held = handoffRetry, held.delivered, held.plan == retry else { return nil }
            handoffRetry = nil
            let meetings = appointments(in: index, excluding: suppressed, at: now)
            return canRetry(retry, in: index, meetings: meetings, at: now) ? retry : nil
        }
        guard let plan = candidate(in: index, excluding: suppressed, at: now), matches(plan) else { return nil }
        markAttempted(plan)
        return plan
    }
}

#if WAXJOT_WATCH_INTENT
#if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
/// A refusal authorizes one foreground retry for the original appointment.
/// No user content or audio goes into this record. A missing record cannot
/// turn a missed background wake into a foreground recording.
struct TrialRecovery: Codable {
    enum Refusal: String, Codable { case activation, timer }
    let id: UUID
    let revision: Date
    let start: Date
    let refusal: Refusal
    private(set) var spent = false

    init(_ plan: Preset, refusal: Refusal) {
        id = plan.id
        revision = plan.revision
        start = plan.start
        self.refusal = refusal
    }

    func matches(_ plan: Preset) -> Bool {
        plan.id == id && plan.revision == revision && plan.start == start
    }

    mutating func take(_ plan: Preset, active: Bool, in index: LibraryIndex, at now: Date) -> Bool {
        guard active, !spent, matches(plan), WatchIntentWindow.permits(plan, in: index, at: now)
        else { return false }
        spent = true
        return true
    }
}
#endif

#endif

/// The paired device may still deliver a trial after a normal app update.
/// Keep the local-only protection in every build, including non-lab builds.
enum WatchIntentWindow {
    static let meeting = UUID(uuidString: "B8605A55-E0ED-4F7D-856A-A3FDF135C34F")!
    // Before the Watch intent, a delayed iPhone job used its own booking ID.
    static let legacyPhoneTrial = UUID(uuidString: "A60D5176-7DFB-4452-88B8-FC386C7F8C82")!
    private static let fixtures: Set<UUID> = [
        meeting, legacyPhoneTrial,
        UUID(uuidString: "949E08F3-B381-42A3-8DAD-1BD45DCD52F6")!,
        UUID(uuidString: "A9AE16B6-466A-4179-B3C9-BD5D7F930FCB")!,
        UUID(uuidString: "8D29F0C5-2188-4851-85B1-27BA71FBF0B6")!,
        UUID(uuidString: "D6AC6050-F006-4815-8496-9ABD523073F8")!,
        UUID(uuidString: "2B91DBC6-CAD4-4256-BF33-45270B9EB448")!,
        UUID(uuidString: "150BE0AE-CB82-4E11-A338-2E378D9CCA9F")!,
        UUID(uuidString: "99B56098-CD2D-423E-BB82-63C76296A621")!,
        UUID(uuidString: "B3E9C54C-AE72-49F6-BAE8-6495BCEFF1C5")!,
        UUID(uuidString: "818A4568-3B83-4E76-A287-A05423714CFD")!,
        UUID(uuidString: "5EA4F480-3CD0-4F0D-8D92-6317E3AE514C")!,
        UUID(uuidString: "A15C5B91-E7F5-4B9F-97EF-174F267CF0B0")!,
        UUID(uuidString: "30D3C126-7D6E-4675-AA16-4AEB0BE4C5F6")!,
        UUID(uuidString: "35670DDB-487D-40BD-A9FA-C325C2E9FC25")!,
        UUID(uuidString: "122B59E4-7601-4758-9172-673489330568")!,
    ]

    static func isLocalFixture(_ id: UUID) -> Bool { fixtures.contains(id) }

    static func isRetiredFixture(_ id: UUID) -> Bool {
        #if WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        if id == meeting { return false }
        #endif
        return isLocalFixture(id)
    }
}

#if WAXJOT_WATCH_INTENT
/// Revalidate the booking when executing an intent on behalf of the current trial.
extension WatchIntentWindow {
    static func scenePermitsTrial(active: Bool) -> Bool {
        #if WAXJOT_FOREGROUND_TRIAL
        active
        #else
        !active
        #endif
    }

    #if WAXJOT_LOCAL_REFRESH
    /// Record a cold launch or callback even if scene initialization or
    /// schedule loading never reaches the booking-specific log.
    enum Lifecycle: String, CaseIterable {
        case appInit, refreshDispatched, refreshOnActor, refreshMissingPlan

        func shouldMark(target: Date?, previous: Date?, at now: Date) -> Bool {
            guard let target, (0..<912).contains(now.timeIntervalSince(target)) else { return false }
            return previous.map { $0 < target } ?? true
        }
    }

    /// Only in-flight companion work can justify waiting. All other
    /// decisions are final for this invocation, including a changed booking.
    enum Hold: String, CaseIterable {
        case gateCancelled, gateScene, gateBlocked, gatePractice, gateBusy
        case gateArmed, gateRecording, gateStarting, gateSuppressed, gatePeer
        case gateClosed, gateBooking, gateRecovery, gateCallbacks, gateContent
        case gateDelegate, gateActivating

        var canSettle: Bool {
            switch self {
            case .gateCallbacks, .gateContent, .gateActivating: true
            default: false
            }
        }
    }

    /// One-way diagnostics for a failed private trial. Only the time of
    /// each known stage can cross to the paired phone. No user content,
    /// audio, device names, or commands are part of this message.
    enum FailureReceipt {
        static let wireKey = WatchTrialKeys.failure
        static let prefix = WatchTrialKeys.prefix
        static let stages = Set([
            "received", "earlyStored", "refreshRequested", "refreshAccepted", "refreshRejected",
            "refreshEntered", "refreshInWindow", "refreshLate", "refreshPending", "foreground",
            "claimedRefresh", "claimedDelivery", "claimedConnectivity", "intentRequested",
            "intentEntered", "intentDeclined", "intentError", "intentInvalidated", "preparing",
            "inputBusy", "inputUnavailable", "activating", "activationCallback", "activated",
            "activationTimedOut", "activationRefused", "emptyInput", "otherInput", "builtIn",
            "noAvailableInputs", "builtInAvailable", "onlyOtherAvailable", "inputHardwareAvailable",
            "inputHardwareUnavailable", "becameActive", "systemDeactivation", "appDeactivation",
            "reactivating", "reactivated", "inputInterrupted", "inputInvalidated", "inputCancelled",
            "inputRejected", "routeUnavailable", "inputTimeout", "committing", "releasedInput",
            "deliveryDeferred", "connectivityDeferred", "refreshExited", "refreshCancelled",
            "activationResumed", "reactivationResumed", "activationHandled", "reactivationHandled",
            "activationSucceeded", "activationFailed", "reactivationSucceeded", "reactivationFailed",
            "timerCancelled", "timerRouteLost", "timerInterruptedBefore", "timerInvoked",
            "timerReturnedFalse", "timerReturnedTrue", "timerInterruptedAfter", "attemptEnded",
            "refreshConsumed", "refreshWaitBegan", "refreshWaitReturned", "refreshChecking",
            "refreshRecorderBusy", "refreshPeerPending", "refreshPeerSettled", "refreshPeerUnsettled",
            "refreshNoCandidate", "refreshVetoed",
            "refreshBeforeClaim", "refreshNoDecision", "refreshHandlerEnded", "refreshOtherCandidate",
            "refreshBlocked", "refreshPractice", "refreshBusy", "refreshActive", "refreshArmed",
            "refreshRecording", "refreshStarting", "refreshAlreadyTried", "refreshSuppressed",
            "refreshStale", "refreshExpired", "refreshWindowMiss", "refreshWaitCancelled",
            "waitFast", "waitEntered", "waitUnsupported", "waitNoDelegate", "waitObservedActivation",
            "waitObservedContent", "waitRegisteredGroup", "waitGroupNotified", "waitTimeout",
            "waitListening", "waitReceivedEvent", "waitCancelled", "waitNeedsActivation",
            "waitHasContent", "waitBeforeYield", "waitAfterYield", "waitSettled", "waitRecheck",
            "waitStreamEnded", "claimedForeground", "foregroundWait", "foregroundDeclined",
            "foregroundEnded", "timerForeground", "clockInvalid", "exclusiveConfigured", "recoveryEligible",
            "gateWaiting", "gateSettled", "gateUnsettled",
            "inputGateWaiting", "inputGateSettled", "inputGateUnsettled"
        ]).union(Hold.allCases.map(\.rawValue)).union(Lifecycle.allCases.map(\.rawValue))

        static func snapshot(_ plan: Preset, at now: Date, event: (String) -> Date?) -> [String: Date]? {
            guard plan.id == WatchIntentWindow.meeting, !plan.cancelled,
                  plan.usesFiveMinuteWatchStandby, plan.end.timeIntervalSince(plan.start) == 12,
                  event("ready") == nil, now.timeIntervalSince(plan.watchStandbyStart) >= 0,
                  now.timeIntervalSince(plan.end) < 600 else { return nil }
            var data = ["target": plan.start, "revision": plan.revision, "attemptEnded": now]
            for stage in stages where stage != "attemptEnded" {
                if let time = event(stage), time.timeIntervalSince(plan.revision) >= 0, time < plan.end.addingTimeInterval(600) {
                    data[stage] = time
                }
            }
            return data
        }

        static func accepts(_ data: [String: Date], target: Date, revision: Date) -> Bool {
            guard data["revision"] == revision, data["target"] == target, target > revision,
                  let end = data["attemptEnded"], end.timeIntervalSince(target) >= -300,
                  end.timeIntervalSince(target) < 612 else { return false }
            return data.allSatisfy { key, time in
                (key == "revision" || key == "target" || stages.contains(key)) &&
                    time.timeIntervalSince(revision) >= 0 && time.timeIntervalSince(target) < 612
            }
        }
    }

    static func maySend(_ plan: Preset, target: Date, revision: Date, released: Date, at now: Date) -> Bool {
        plan.id == meeting && plan.usesFiveMinuteWatchStandby && !plan.cancelled &&
            plan.end.timeIntervalSince(plan.start) == 12 &&
            plan.start == target && plan.revision == revision && released.timeIntervalSince(revision) >= 0 &&
            now.timeIntervalSince(released) >= 0 && now < plan.watchStandbyStart
    }
    #endif

    static func permits(_ plan: Preset, in index: LibraryIndex, at now: Date) -> Bool {
        plan.id == meeting && plan.usesFiveMinuteWatchStandby &&
            plan.end.timeIntervalSince(plan.start) == 12 &&
            !index.pendingStops.contains(plan.id) &&
            !index.meetings.contains(where: { $0.id == plan.id }) &&
            !index.presets.contains(where: {
                $0.id != plan.id && !$0.cancelled && !index.deleted.contains($0.id) &&
                    !index.finished.contains($0.id) && $0.start < plan.end && $0.end > plan.start
            }) &&
            plan.watchMayPrepare(at: now, in: index)
    }
}
#endif

#if WAXJOT_WATCH_INTENT && WAXJOT_INPUT_RETRY
/// Only an empty input can be transient. This policy never admits a
/// non-built-in route or retries an interrupted or obsolete booking.
struct WatchInputRetry {
    enum Source { case empty, builtIn, other }
    enum Action: Equatable { case wait(Int), refresh, commit, abort }
    private static let attempts: [Action] = [
        .wait(100), .wait(250), .wait(500), .wait(750), .refresh,
        .wait(200), .wait(500), .wait(1000), .wait(1500)
    ]
    private var step = 0
    private var finished = false

    mutating func next(_ input: Source, eligible: Bool, remaining: TimeInterval) -> Action {
        guard !finished, eligible, remaining.isFinite, remaining > 0.1, input != .other else {
            finished = true
            return .abort
        }
        if input == .builtIn {
            finished = true
            return .commit
        }
        guard step < Self.attempts.count else {
            finished = true
            return .abort
        }
        let action = Self.attempts[step]
        if case let .wait(ms) = action, remaining < Double(ms) / 1000 + 0.1 {
            finished = true
            return .abort
        }
        step += 1
        return action
    }
}
#endif

#if WAXJOT_WATCH_INTENT && WAXJOT_INPUT_RETRY && WAXJOT_ASYNC_ACTIVATION
/// A timeout ends our wait, but a hardware activation can still complete.
/// Keep its token until the callback arrives so stale completions can never
/// arm a second timer or be mistaken for a new request.
@MainActor
final class WatchActivation {
    nonisolated static func allowance(remaining: TimeInterval) -> TimeInterval {
        guard remaining.isFinite, remaining > 0.5, remaining <= 300 else { return 0 }
        return remaining - 0.5
    }

    enum Outcome: Equatable { case active, refused(Int), timeout, cancelled }
    struct Reply {
        let outcome: Outcome
        let callback: Date?
    }
    typealias Callback = @Sendable (Bool, Int) -> Void
    private var outstanding: UUID?
    private var waiter: CheckedContinuation<Reply, Never>?
    private var alarm: Task<Void, Never>?

    func request(timeout: Duration,
                 measured: (@MainActor @Sendable (Date, Date, Bool) -> Void)? = nil,
                 start: (@escaping Callback) -> Void,
                 late: @escaping @MainActor @Sendable () -> Void) async -> Reply {
        guard outstanding == nil, timeout > .zero, !Task.isCancelled else {
            return Reply(outcome: .cancelled, callback: nil)
        }
        let id = UUID()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                outstanding = id
                waiter = continuation
                alarm = Task { @MainActor [weak self] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) }
                    catch { return }
                    guard let self, outstanding == id else { return }
                    finish(.timeout, at: nil)
                }
                start { [weak self] ok, code in
                    let arrival = Date.now
                    Task { @MainActor in
                        guard let self, self.outstanding == id else { return }
                        let handled = Date.now
                        // Record after deciding the outcome so instrumentation
                        // can never push an on-time callback past its deadline.
                        defer { measured?(arrival, handled, ok) }
                        self.outstanding = nil
                        guard self.waiter != nil else {
                            if ok { late() }
                            return
                        }
                        // A resumed app may process this event before the alarm.
                        if ContinuousClock.now >= deadline {
                            self.finish(.timeout, at: arrival)
                        } else {
                            self.finish(ok ? .active : .refused(code), at: arrival)
                        }
                    }
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                if let self, self.outstanding == id { self.cancel() }
            }
        }
    }

    func cancel() { finish(.cancelled, at: nil) }

    private func finish(_ outcome: Outcome, at when: Date?) {
        alarm?.cancel()
        alarm = nil
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: Reply(outcome: outcome, callback: when))
    }
}
#endif
