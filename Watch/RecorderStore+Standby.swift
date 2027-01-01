import Foundation
import WatchKit

extension RecorderStore {
    /// Keep only the last few stage times, never meeting IDs, titles or
    /// content. These diagnostics cannot authorize a recording or handoff.
    private func markStandby(_ stage: String) {
        UserDefaults.standard.set(Date(), forKey: "waxjot.standby." + stage)
    }

    // Queue the next meeting before watchOS suspends us. An untimed manual
    // recording has no known release date, so wait for its normal Stop.
    private var watchRecorderOccupiedUntil: Date? {
        if let armedPreset { return armedPreset.end }
        return currentID == nil ? nil : endTime ?? .distantFuture
    }

    #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
    /// Only the signed, single-slot test reports these extra timestamps.
    /// None of the markers are consulted to decide whether to use audio.
    private var localTrial: Preset? {
        presets.first {
            $0.id == WatchIntentWindow.meeting && $0.usesFiveMinuteWatchStandby &&
                !$0.cancelled && $0.end.timeIntervalSince($0.start) == 12
        }
    }
    #endif

    #if WAXJOT_FOREGROUND_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
    // Control for the single signed appointment only. The normal calendar,
    // recording intent, input activation and recorder use their usual paths.
    func scheduleVisibleTrial(at now: Date) -> Bool {
        guard let plan = localTrial, plan.start > now, !watchRefresh.hasAttempted(plan),
              !suppressedStarts.contains(plan.id), !index.pendingStops.contains(plan.id),
              !index.deleted.contains(plan.id), !index.finished.contains(plan.id),
              !presets.contains(where: {
                  $0.id != plan.id && !$0.cancelled && $0.start < plan.end && $0.end > now &&
                  $0.target.includes(.watch) && !index.deleted.contains($0.id) && !index.finished.contains($0.id)
              }) else { return false }
        WatchDelayLab.first("foreground", for: plan)
        scheduleTimer = Task { @MainActor [weak self] in
            while plan.watchStandbyStart > Date() {
                do { try await Task.sleep(for: .seconds(max(0.01, plan.watchStandbyStart.timeIntervalSinceNow))) }
                catch { return }
            }
            guard let self, !Task.isCancelled, active else { return }
            WatchDelayLab.first("foregroundWait", for: plan)
            guard await peer.finishPendingScheduleChanges(), !Task.isCancelled,
                  canPrepareTrial, peer.canPrepareAfterDelivery, otherID == nil,
                  !peerControl.isClosed(plan.id), trialCaptureIdle else { return }
            // A second activation or cold launch must not retry a declined test.
            let key = WatchTrialKeys.prefix + "attemptRevision"
            guard (UserDefaults.standard.object(forKey: key) as? Date) != plan.revision,
                  watchRefresh.claimForegroundTrial(plan, active: active, in: index,
                      excluding: suppressedStarts, at: .now) != nil else { return }
            UserDefaults.standard.set(plan.revision, forKey: key)
            WatchDelayLab.first("claimedForeground", for: plan)
            // A routine planNext can cancel the waiting task. Once claimed,
            // the intent itself owns the rechecks up to the recorder call.
            Task { @MainActor in
                let armed = await WatchIntentTrial.invoke(plan, on: self)
                if !armed { WatchDelayLab.first("foregroundDeclined", for: plan) }
                WatchDelayLab.first("foregroundEnded", for: plan)
                #if !targetEnvironment(simulator)
                if !armed, self.localTrial?.revision == plan.revision { self.peer.sendTrialFailure(for: plan) }
                #endif
            }
        }
        return true
    }
    #endif

    #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
    private var trialRecovery: TrialRecovery? {
        let key = WatchTrialKeys.prefix + "recoveryState"
        guard let bytes = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(TrialRecovery.self, from: bytes)
    }

    private func saveRecovery(_ value: TrialRecovery) -> Bool {
        guard let bytes = try? JSONEncoder().encode(value) else { return false }
        UserDefaults.standard.set(bytes, forKey: WatchTrialKeys.prefix + "recoveryState")
        return trialRecovery?.spent == value.spent && trialRecovery?.revision == value.revision
    }

    private func idleAfterFailedTrial(_ plan: Preset) -> Bool {
        idleForStandby && trialCaptureIdle && otherID == nil && !peerControl.isClosed(plan.id) &&
            !recoveryQueue.contains(where: { $0.meeting.id == plan.id }) &&
            !suppressedStarts.contains(plan.id) &&
            WatchIntentWindow.permits(plan, in: index, at: .now)
    }

    // No retry on timeout, cancellation, transfer failure, external mic or
    // an accepted timer. Reopening the app must find a confirmed refusal.
    func scheduleTrialRecovery(at now: Date) -> Bool {
        guard active, let plan = localTrial, plan.start > now,
              let refusal = trialRecovery, refusal.matches(plan), !refusal.spent,
              idleAfterFailedTrial(plan) else { return false }
        scheduleTimer = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, await peer.finishPendingScheduleChanges(),
                  !Task.isCancelled, active, peer.canPrepareAfterDelivery, idleAfterFailedTrial(plan),
                  var gate = trialRecovery, gate.take(plan, active: active, in: index, at: .now),
                  saveRecovery(gate) else { return }
            WatchDelayLab.first("recoveryClaimed", for: plan)
            Task { @MainActor in
                let armed = await WatchIntentTrial.invoke(plan, on: self, recovering: true)
                WatchDelayLab.first(armed ? "recoveryReady" : "recoveryDeclined", for: plan)
            }
        }
        return true
    }
    #endif

    func requestPreparationWake() {
        // WatchKit aborts if a refresh is submitted before its handler is
        // installed. Do not reserve the wake until we can actually submit it.
        var excluded = suppressedStarts
        #if WAXJOT_FOREGROUND_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        excluded.insert(WatchIntentWindow.meeting)
        #endif
        guard !blocked, !practice,
              WKApplication.shared().delegate?.responds(to: NSSelectorFromString("handleBackgroundTasks:")) == true,
              let wake = watchRefresh.request(in: index, excluding: excluded,
                                              occupiedUntil: watchRecorderOccupiedUntil,
                                              finishing: armedPreset, at: .now) else { return }
        markStandby("requested")
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        let trial = localTrial.flatMap { $0.id == wake.id && $0.revision == wake.revision ? $0 : nil }
        if let trial {
            WatchDelayLab.first("refreshTarget", for: trial, at: wake.date)
            WatchDelayLab.first("refreshRequested", for: trial)
        }
        #endif
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: wake.date, userInfo: WatchPreparation.identifier as NSString
        ) { [weak self] error in
            #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
            if let trial {
                WatchDelayLab.first(error == nil ? "refreshAccepted" : "refreshRejected", for: trial)
            }
            #endif
            guard error != nil else { return }
            Task { @MainActor in
                self?.markStandby("rejected")
                self?.watchRefresh.rejected(wake)
            }
        }
    }

    private var idleForStandby: Bool {
        !blocked && !practice && !busy && armedPreset == nil &&
        currentID == nil && pendingStart == nil
    }

    private var canPrepareInBackground: Bool { !active && idleForStandby }

    #if WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
    private var canPrepareTrial: Bool {
        idleForStandby && WatchIntentWindow.scenePermitsTrial(active: active)
    }
    #endif

    /// A live status exchange can be the only execution time in the final
    /// hour. The delegate still owns a callback when it invokes us. Defer
    /// until it and any edits queued behind it have been applied.
    func prepareOnDelivery(matching received: Preset?) {
        #if WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        if let received, received.id == WatchIntentWindow.meeting {
            WatchDelayLab.first("offered", for: received)
            #if WAXJOT_LOCAL_REFRESH
            // planNext() has already requested the WatchKit wake for this
            // revision. An early delivery must not initiate audio preparation.
            if received.start.timeIntervalSinceNow > received.watchEarlyLead {
                if localTrial?.revision == received.revision {
                    WatchDelayLab.first("earlyStored", for: received)
                }
                return
            }
            #endif
            guard canPrepareInBackground, WatchIntentWindow.permits(received, in: index, at: .now) else {
                WatchDelayLab.first("notEligible", for: received)
                return
            }
            // Begin while handling this specific background opportunity.
            // A second queued Task may not run until a later system wake.
            // claim() serializes competing delivery and refresh paths.
            Task.immediate { @MainActor [weak self] in
                guard let self else { return }
                WatchDelayLab.first("running", for: received)
                if !peer.canPrepareAfterDelivery { WatchDelayLab.first("settling", for: received) }
                guard await peer.finishPendingScheduleChanges(),
                      WatchIntentWindow.permits(received, in: index, at: .now) else {
                    WatchDelayLab.first("unsettled", for: received)
                    return
                }
                WatchDelayLab.first("settled", for: received)
                await prepareAfterDelivery(only: received)
            }
            return
        }
        #endif
        guard deliveryPreparation == nil, canPrepareInBackground,
              let plan = watchRefresh.candidate(in: index, excluding: suppressedStarts, at: .now),
              received.map({ $0.id == plan.id && $0.revision == plan.revision }) ?? true else { return }
        deliveryPreparation = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { deliveryPreparation = nil }
            markStandby("delivery")
            guard await peer.finishPendingScheduleChanges() else { markStandby("pending"); return }
            await prepareAfterDelivery()
        }
    }

    /// Named and connectivity tasks keep watchOS execution time through
    /// the decision. All three entry points share a single revision claim.
    func handlePreparationWake(refresh: Bool) async {
        await processPreparationWake(refresh: refresh)
        await peer.finishPreparingWatchTransfers()
        // WatchKit can suspend the app on return, including on a delivery
        // that stored a distant meeting but had no audio work to perform.
        await reminders.flushPending()
    }

    private func processPreparationWake(refresh: Bool) async {
        var retry: Preset?
        var trace: Preset?
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        // The first in-window handler reports its return even without an
        // intent. Only a handler with a real decision can report owner exit.
        var trialDecision: (plan: Preset, armed: Bool)?
        defer {
            if let trialDecision {
                if Task.isCancelled { WatchDelayLab.first("refreshCancelled", for: trialDecision.plan) }
                WatchDelayLab.first("refreshExited", for: trialDecision.plan)
            }
            if let trace {
                if Task.isCancelled { WatchDelayLab.first("refreshCancelled", for: trace) }
                if trialDecision == nil { WatchDelayLab.first("refreshNoDecision", for: trace) }
                WatchDelayLab.first("refreshHandlerEnded", for: trace)
            }
            #if !targetEnvironment(simulator)
            if let trialDecision {
                if !trialDecision.armed { peer.sendTrialFailure(for: trialDecision.plan) }
            } else if let trace, localTrial?.revision == trace.revision {
                peer.sendTrialFailure(for: trace)
            }
            #endif
        }
        #endif
        if refresh {
            #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
            WatchDelayLab.observe(.refreshOnActor)
            let trial = localTrial
            if trial == nil { WatchDelayLab.observe(.refreshMissingPlan) }
            if let trial {
                let now = Date()
                WatchDelayLab.first("refreshEntered", for: trial, at: now)
                let phase = now < trial.watchStandbyStart ? "refreshEarly" :
                    (now < trial.start ? "refreshInWindow" : "refreshLate")
                if WatchDelayLab.first(phase, for: trial, at: now), phase == "refreshInWindow" {
                    trace = trial
                }
            }
            #endif
            markStandby("refresh")
            retry = watchRefresh.consumed(in: index, excluding: suppressedStarts,
                                          occupiedUntil: watchRecorderOccupiedUntil, at: .now)
            traceRefresh("refreshConsumed", trace)
            let settled: Bool
            if let trace {
                traceRefresh("refreshWaitBegan", trace)
                settled = await withTaskCancellationHandler {
                    await peer.finishPendingScheduleChanges(tracing: trace)
                } onCancel: {
                    #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
                    WatchDelayLab.first("refreshWaitCancelled", for: trace)
                    #endif
                }
                traceRefresh("refreshWaitReturned", trace)
            } else {
                settled = await peer.finishPendingScheduleChanges()
            }
            guard settled else {
                traceRefresh("refreshPending", trace)
                markStandby("pending")
                requestPreparationWake()
                return
            }
        } else {
            guard await peer.handleBackgroundDelivery() else { return }
        }
        guard !Task.isCancelled else { return }
        finishElapsedWatchCapture()
        traceRefresh("refreshChecking", trace)
        await prepareAfterDelivery(retry: retry, source: refresh ? .refresh : .connectivity,
                                   tracing: trace) { plan, armed in
            #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
            if refresh { trialDecision = (plan, armed) }
            #endif
        }
    }

    private func traceRefresh(_ stage: String, _ trial: Preset?) {
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        if let trial { WatchDelayLab.first(stage, for: trial) }
        #endif
    }

    private enum PreparationSource: String {
        case refresh = "claimedRefresh"
        case connectivity = "claimedConnectivity"
        case delivery = "claimedDelivery"
    }

    private func prepareAfterDelivery(retry: Preset? = nil, only received: Preset? = nil,
                                      source: PreparationSource = .delivery,
                                      tracing trial: Preset? = nil,
                                      trialResult: (Preset, Bool) -> Void = { _, _ in }) async {
        defer { requestPreparationWake() }
        guard !Task.isCancelled else { traceRefresh("refreshCancelled", trial); return }
        guard canPrepareInBackground else {
            if let trial {
                traceRefresh("refreshRecorderBusy", trial)
                let reason = blocked ? "refreshBlocked" : practice ? "refreshPractice" :
                    busy ? "refreshBusy" : active ? "refreshActive" : armedPreset != nil ? "refreshArmed" :
                    currentID != nil ? "refreshRecording" : "refreshStarting"
                traceRefresh(reason, trial)
            }
            return
        }
        var beforeDrain: Preset?
        if !peer.canPrepareAfterDelivery {
            traceRefresh("refreshPeerPending", trial)
            // A new callback can arrive after the first wait. Keep the
            // named wake just long enough for one bounded recheck. Never
            // bypass an outstanding cancellation or restart a recorder.
            guard source == .refresh,
                  let original = retry ?? watchRefresh.candidate(in: index, excluding: suppressedStarts, at: .now)
            else { return }
            beforeDrain = original
            guard await peer.finishPendingScheduleChanges(tracing: trial),
                  !Task.isCancelled, canPrepareInBackground, peer.canPrepareAfterDelivery else {
                traceRefresh("refreshPeerUnsettled", trial)
                return
            }
            traceRefresh("refreshPeerSettled", trial)
        }
        if let received {
            guard let candidate = watchRefresh.candidate(in: index, excluding: suppressedStarts, at: .now),
                  candidate.id == received.id, candidate.revision == received.revision else { return }
        }
        traceRefresh("refreshBeforeClaim", trial)
        let claimTime = Date.now
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        // A reconnect can finish draining first. Leave this single private
        // trial unclaimed so the named wake awaits the entire attempt.
        #if WAXJOT_FOREGROUND_TRIAL
        if (retry ?? watchRefresh.candidate(in: index, excluding: suppressedStarts, at: claimTime))?.id
            == WatchIntentWindow.meeting { return }
        #endif
        #if WAXJOT_RECOVERY_TRIAL
        if let plan = localTrial, trialRecovery?.matches(plan) == true,
           (retry ?? watchRefresh.candidate(in: index, excluding: suppressedStarts, at: claimTime))?.id == plan.id {
            return
        }
        #endif
        if source != .refresh,
           let candidate = retry ?? watchRefresh.candidate(in: index, excluding: suppressedStarts, at: claimTime),
           candidate.id == WatchIntentWindow.meeting, candidate.usesFiveMinuteWatchStandby {
            WatchDelayLab.first(source == .delivery ? "deliveryDeferred" : "connectivityDeferred", for: candidate)
            return
        }
        #endif
        guard let plan = watchRefresh.claim(in: index, excluding: suppressedStarts, at: claimTime,
                                            retry: retry, afterDrain: beforeDrain) else {
            if let trial {
                traceRefresh("refreshNoCandidate", trial)
                if watchRefresh.hasAttempted(trial) { traceRefresh("refreshAlreadyTried", trial) }
                if suppressedStarts.contains(trial.id) { traceRefresh("refreshSuppressed", trial) }
                if !presets.contains(trial) { traceRefresh("refreshStale", trial) }
                if claimTime.timeIntervalSince(trial.start) >= 0 { traceRefresh("refreshExpired", trial) }
                if claimTime < trial.watchStandbyStart { traceRefresh("refreshWindowMiss", trial) }
            }
            return
        }
        if let trial, trial.id != plan.id || trial.revision != plan.revision {
            traceRefresh("refreshOtherCandidate", trial)
        }
        // A late status from another meeting cannot veto this timer. The
        // phone owning or closing this exact backup still rules out a retry.
        guard (!plan.usesPhoneBackup && retry == nil) ||
              (otherID != plan.id && !peerControl.isClosed(plan.id)) else {
            traceRefresh("refreshVetoed", trial)
            return
        }
        // No prompt, no untimed start. If the OS refuses the microphone the
        // phone retains its fallback and a foreground retry remains possible.
        if retry != nil { markStandby("handoffRetry") }
        markStandby("attempt")
        #if WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        if plan.id == WatchIntentWindow.meeting {
            #if WAXJOT_LOCAL_REFRESH
            WatchDelayLab.first(source.rawValue, for: plan)
            #endif
            #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
            // An intent can fail before entering withTrialInput. A refusal
            // from an older invocation must never authorize this revision.
            capture.clearTrialRefusal()
            #endif
            let success = await WatchIntentTrial.invoke(plan, on: self)
            #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
            if !success, source == .refresh, !active, !Task.isCancelled,
               let failure = capture.trialRefusal, idleAfterFailedTrial(plan),
               saveRecovery(TrialRecovery(plan, refusal: failure)) {
                WatchDelayLab.first("recoveryEligible", for: plan)
            }
            #endif
            trialResult(plan, success)
            markStandby(success ? "armed" : "declined")
            return
        }
        #endif
        if prepareRecorder(plan, fromWatchWake: true) {
            markStandby("armed")
        } else {
            markStandby("declined")
        }
    }
}

#if WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
import AppIntents

/// Private control. Calling this from Shortcuts without an in-flight,
/// matching ticket records a dispatch timestamp only. It cannot start audio.
struct PrepareWaxJotWatchIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Check WaxJot Watch recording"
    static let description = IntentDescription("Test whether the Watch can perform the scheduled recording action.")
    static let supportedModes: IntentModes = .background
    @available(watchOS 27, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Test ticket")
    var ticket: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        try Task.checkCancellation()
        guard let ticket, let request = WatchIntentTrial.consume(ticket) else {
            UserDefaults.standard.set(Date(), forKey: WatchTrialKeys.prefix + "controlEntered")
            return .result(value: false)
        }
        let plan = request.plan
        WatchDelayLab.first("intentEntered", for: plan)
        let allowed = await request.store.performWatchTrial(plan, recovering: request.recovering)
        WatchDelayLab.first(allowed ? "intentPrepared" : "intentDeclined", for: plan)
        return .result(value: allowed)
    }
}

@MainActor
enum WatchIntentTrial {
    struct Request {
        let ticket: String
        let plan: Preset
        let store: RecorderStore
        let recovering: Bool
    }

    private static var pending: Request?
    private(set) static var isExecuting = false

    static func consume(_ ticket: String) -> Request? {
        guard let request = pending, request.ticket == ticket else { return nil }
        pending = nil
        return request
    }

    static func prepare(_ plan: Preset, store: RecorderStore) -> Bool {
        guard !isExecuting else { return false }
        isExecuting = true
        defer { isExecuting = false }
        return store.prepareRecorder(plan, fromWatchWake: true)
    }

    /// The background delivery gave our process time. Use Apple's in-app
    /// invocation API, without donating the test or calling perform directly.
    /// This does not simulate an external Shortcuts or Siri invocation.
    static func invoke(_ plan: Preset, on store: RecorderStore, recovering: Bool = false) async -> Bool {
        #if !WAXJOT_RECOVERY_TRIAL
        guard !recovering else { return false }
        #endif
        guard !Task.isCancelled, pending == nil,
              recovering ? store.active : WatchIntentWindow.scenePermitsTrial(active: store.active),
              WatchIntentWindow.permits(plan, in: store.index, at: .now) else { return false }
        let request = Request(ticket: UUID().uuidString, plan: plan, store: store, recovering: recovering)
        pending = request
        defer { if pending?.ticket == request.ticket { pending = nil } }
        let intent = PrepareWaxJotWatchIntent()
        intent.ticket = request.ticket
        WatchDelayLab.first("intentRequested", for: plan)
        do {
            let accepted: Bool = try await intent(donate: false)
            WatchDelayLab.first("intentReturned", for: plan)
            return accepted
        } catch {
            WatchDelayLab.first("intentError", for: plan)
            return false
        }
    }
}

extension RecorderStore {
    fileprivate func performWatchTrial(_ plan: Preset, recovering: Bool) async -> Bool {
        #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
        func hold() -> WatchIntentWindow.Hold? {
            if Task.isCancelled { return .gateCancelled }
            if recovering ? !active : !WatchIntentWindow.scenePermitsTrial(active: active) { return .gateScene }
            if blocked { return .gateBlocked }
            if practice { return .gatePractice }
            if busy { return .gateBusy }
            if armedPreset != nil { return .gateArmed }
            if currentID != nil { return .gateRecording }
            if pendingStart != nil { return .gateStarting }
            if suppressedStarts.contains(plan.id) { return .gateSuppressed }
            if otherID != nil { return .gatePeer }
            if peerControl.isClosed(plan.id) { return .gateClosed }
            if !WatchIntentWindow.permits(plan, in: index, at: .now) { return .gateBooking }
            if recovering {
                guard let gate = trialRecovery, gate.spent, gate.matches(plan),
                      idleAfterFailedTrial(plan) else { return .gateRecovery }
            }
            return peer.trialDeliveryHold
        }
        // Keep the reason from the failed check. Reading the peer again
        // might already show the formerly pending callback as complete.
        var lastHold: WatchIntentWindow.Hold?
        var waitedBeforeInput = false
        func eligible() -> Bool {
            lastHold = hold()
            guard let reason = lastHold else { return true }
            WatchDelayLab.first(reason.rawValue, for: plan)
            return false
        }
        // A delivery can arrive between the initial inbox check and the
        // asynchronous intent. Settle once, then check every guard again.
        // Never wait through an audio interruption or an invalid booking.
        var blockedBy = hold()
        #if targetEnvironment(simulator)
        if !recovering, blockedBy == nil, ProcessInfo.processInfo.arguments.contains("-holdIntentCallback") {
            blockedBy = .gateCallbacks
        }
        #endif
        if let reason = blockedBy {
            WatchDelayLab.first(reason.rawValue, for: plan)
            guard reason.canSettle else {
                WatchDelayLab.first("intentInvalidated", for: plan)
                return false
            }
            WatchDelayLab.first("gateWaiting", for: plan)
            guard await peer.finishPendingScheduleChanges(tracing: plan) else {
                WatchDelayLab.first("gateUnsettled", for: plan)
                WatchDelayLab.first("intentInvalidated", for: plan)
                return false
            }
            WatchDelayLab.first("gateSettled", for: plan)
        }
        #else
        func eligible() -> Bool {
            return !Task.isCancelled && canPrepareTrial && peer.canPrepareAfterDelivery &&
                !suppressedStarts.contains(plan.id) && otherID == nil && !peerControl.isClosed(plan.id) &&
                WatchIntentWindow.permits(plan, in: index, at: .now)
        }
        #endif
        func settleBeforeInput() async -> Bool {
            #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
            // Both pre-input checkpoints share one extra wait. No new
            // claim, foreground recovery, polling or audio retry.
            guard !waitedBeforeInput, !recovering, !active, lastHold?.canSettle == true else { return false }
            waitedBeforeInput = true
            WatchDelayLab.first("inputGateWaiting", for: plan)
            guard await peer.finishPendingScheduleChanges(tracing: plan) else {
                WatchDelayLab.first("inputGateUnsettled", for: plan)
                return false
            }
            WatchDelayLab.first("inputGateSettled", for: plan)
            // A cancellation, edit, manual start or another delivery may
            // have taken effect while the main actor was available.
            return trialCaptureIdle
            #else
            return false
            #endif
        }
        if !eligible() {
            guard await settleBeforeInput(), eligible() else {
                WatchDelayLab.first("intentInvalidated", for: plan)
                return false
            }
        }
        #if WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
        guard trialCaptureIdle else { WatchDelayLab.first("inputBusy", for: plan); return false }
        if recovering {
            WatchDelayLab.first("recoveryPreparing", for: plan)
        } else {
            WatchDelayLab.first("preparing", for: plan, preparingForeground: active)
        }
        return await capture.withTrialInput(plan, recovering: recovering, eligible: eligible,
                                            settleBeforeInput: settleBeforeInput) {
            guard eligible(), self.trialCaptureIdle else { return false }
            #if WAXJOT_FOREGROUND_TRIAL
            WatchDelayLab.first("timerForeground", for: plan)
            #endif
            return WatchIntentTrial.prepare(plan, store: self)
        }
        #else
        return WatchIntentTrial.prepare(plan, store: self)
        #endif
    }
}
#endif
