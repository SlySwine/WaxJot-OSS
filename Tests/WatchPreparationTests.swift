import Foundation
import Testing
@testable import WaxJotCore

@Suite("Unattended Watch preparation")
struct WatchPreparationTests {
    let now = Date(timeIntervalSinceReferenceDate: 832_000_000)

    func appointment(_ seconds: TimeInterval = 2 * 86_400, mic: ScheduledMics = .watch) -> Preset {
        let start = now.addingTimeInterval(seconds)
        return Preset(title: "Meeting", start: start, end: start.addingTimeInterval(900),
                      revision: now.addingTimeInterval(-60), microphones: mic, prepareEarly: true)
    }

    @Test func onePublicationWakeForAHeldTimerNeverDisplacesTheNextBooking() throws {
        let held = appointment(230)
        let next = appointment(1800)
        let index = LibraryIndex(presets: [held])
        var planner = WatchPreparation()
        planner.markAttempted(held)
        let slot = planner.request(in: index, occupiedUntil: held.end, finishing: held, at: now)
        let first = try #require(slot)
        #expect(first.date == held.end.addingTimeInterval(3))
        #expect(planner.request(in: index, occupiedUntil: held.end, finishing: held, at: now) == nil)
        let pair = LibraryIndex(presets: [held, next])
        let replacement = planner.request(in: pair, occupiedUntil: held.end, finishing: held, at: now)
        let nextWake = try #require(replacement)
        #expect(nextWake.id == next.id && nextWake.date == held.end)
        #expect(planner.request(in: pair, occupiedUntil: held.end, finishing: held, at: now) == nil)
        planner.rejected(first)
        #expect(planner.request(in: pair, occupiedUntil: held.end, finishing: held, at: now) == nil)
        #expect(!planner.hasAttempted(next))
    }

    @Test func publicationRequiresMatchingTimerAndDoesNotSpendAnotherMicAttempt() {
        let p = appointment(220)
        let index = LibraryIndex(presets: [p])
        var stale = p
        stale.revision = now
        var planner = WatchPreparation()
        planner.markAttempted(p)
        #expect(planner.request(in: index, occupiedUntil: p.end, at: now) == nil)
        #expect(planner.request(in: index, occupiedUntil: p.end, finishing: stale, at: now) == nil)
        var suppressed = planner
        #expect(suppressed.request(in: index, excluding: [p.id], occupiedUntil: p.end, finishing: p, at: now) == nil)
        #expect(planner.request(in: index, occupiedUntil: p.end, finishing: p, at: now) != nil)
        let late = p.end.addingTimeInterval(20)
        #expect(planner.consumed(in: index, occupiedUntil: p.end, at: late) == nil)
        #expect(planner.request(in: index, occupiedUntil: p.end, finishing: p, at: late) == nil)
        #expect(planner.claim(in: index, at: late) == nil)
        #expect(planner.savedRefresh == nil)
    }

    @Test(arguments: ["949E08F3-B381-42A3-8DAD-1BD45DCD52F6", "A9AE16B6-466A-4179-B3C9-BD5D7F930FCB",
                      "A60D5176-7DFB-4452-88B8-FC386C7F8C82"])
    func retiredTrialCannotTakeOverAWindowOnUpgrade(_ raw: String) {
        var old = appointment(240)
        old.id = UUID(uuidString: raw)!
        old.end = old.start.addingTimeInterval(12)
        old.fiveMinuteWatchStandby = old.id != WatchIntentWindow.legacyPhoneTrial
        var index = LibraryIndex()
        _ = index.merge(old)
        var wake = WatchPreparation()
        #expect(wake.request(in: index, at: now) == nil)
        _ = wake.consumed(in: index, at: now)
        #expect(wake.claim(in: index, at: now) == nil)
        #expect(!old.watchMayPrepare(at: now, in: index))
        #expect(!Admission.canStart(old, at: old.start, index: index, automatic: true, device: .watch))
        let next = appointment(7300)
        _ = index.merge(next)
        #expect(wake.request(in: index, at: now)?.id == next.id)
        #expect(!wake.hasAttempted(old))
    }

    @Test func lateCompanionCallbackCannotSubstituteAnotherBookingOrSpendTheNewRevision() {
        let original = appointment(190)
        let index = LibraryIndex(presets: [original])
        var wake = WatchPreparation()
        let later = now.addingTimeInterval(0.125)
        var changed = original
        changed.revision = now
        let edited = LibraryIndex(presets: [changed])
        var cancelled = changed
        cancelled.cancelled = true
        let replacement = appointment(210)
        let removed = LibraryIndex(presets: [cancelled, replacement])
        #expect(wake.claim(in: removed, at: later, afterDrain: original) == nil)
        #expect(!wake.hasAttempted(replacement))
        #expect(wake.claim(in: edited, at: later, afterDrain: original) == nil)
        #expect(!wake.hasAttempted(changed))
        #expect(wake.claim(in: index, excluding: [original.id], at: later, afterDrain: original) == nil)
        #expect(wake.claim(in: index, at: original.start, afterDrain: original) == nil)
        #expect(wake.claim(in: index, at: later, afterDrain: original) == original)
        #expect(wake.claim(in: index, at: later, afterDrain: original) == nil)
    }

    #if WAXJOT_WATCH_INTENT
    #if WAXJOT_LOCAL_REFRESH
    @Test func wakeBreadcrumbsStayInsideOnePrivateWindowAndDoNotGrantAudio() throws {
        let target = now.addingTimeInterval(-60)
        let oldTrial = try #require(UUID(uuidString: "949E08F3-B381-42A3-8DAD-1BD45DCD52F6"))
        #expect(WatchIntentWindow.isLocalFixture(oldTrial) && oldTrial != WatchIntentWindow.meeting)
        for stage in WatchIntentWindow.Lifecycle.allCases {
            #expect(!stage.shouldMark(target: nil, previous: nil, at: now))
            #expect(!stage.shouldMark(target: target, previous: nil, at: target.addingTimeInterval(-1)))
            #expect(stage.shouldMark(target: target, previous: nil, at: target))
            #expect(stage.shouldMark(target: target, previous: target.addingTimeInterval(-1), at: now))
            #expect(!stage.shouldMark(target: target, previous: target, at: now))
            #expect(!stage.shouldMark(target: target, previous: nil, at: target.addingTimeInterval(912)))
        }
        var old = appointment(240)
        old.id = oldTrial
        old.fiveMinuteWatchStandby = true
        old.end = old.start.addingTimeInterval(12)
        #expect(!WatchIntentWindow.permits(old, in: LibraryIndex(presets: [old]), at: now))
    }

    #if WAXJOT_FOREGROUND_TRIAL
    @Test func foregroundControlWaitsForTheCorrectSceneAndRevision() {
        var trial = appointment(330)
        trial.id = WatchIntentWindow.meeting
        trial.end = trial.start.addingTimeInterval(12)
        trial.fiveMinuteWatchStandby = true
        var planner = WatchPreparation()
        let saved = LibraryIndex(presets: [trial])
        let due = trial.watchStandbyStart
        func claim(_ active: Bool, at time: Date, in index: LibraryIndex) -> Preset? {
            planner.claimForegroundTrial(trial, active: active, in: index, excluding: [], at: time)
        }
        #expect(claim(true, at: now, in: saved) == nil)
        #expect(claim(false, at: due, in: saved) == nil)
        var changed = trial
        changed.revision = now
        #expect(claim(true, at: due, in: LibraryIndex(presets: [changed])) == nil)
        changed = trial
        changed.cancelled = true
        #expect(claim(true, at: due, in: LibraryIndex(presets: [changed])) == nil)
        #expect(planner.claimForegroundTrial(trial, active: true, in: saved,
                                            excluding: [trial.id], at: due) == nil)
        #expect(claim(true, at: due, in: saved) == trial)
        #expect(claim(true, at: due, in: saved) == nil)
        #expect(!WatchIntentWindow.scenePermitsTrial(active: false))
        #expect(WatchIntentWindow.scenePermitsTrial(active: true))
        #expect(WatchIntentWindow.isLocalFixture(UUID(uuidString: "99B56098-CD2D-423E-BB82-63C76296A621")!))
    }
    #endif

    #if WAXJOT_EXCLUSIVE_TRIAL
    @Test func exclusiveTrialRequiresAnInactiveWatchAndKeepsAudioLocal() throws {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        var trial = appointment(240)
        trial.id = WatchIntentWindow.meeting
        trial.fiveMinuteWatchStandby = true
        trial.end = trial.start.addingTimeInterval(12)
        #expect(WatchIntentWindow.scenePermitsTrial(active: false))
        #expect(!WatchIntentWindow.scenePermitsTrial(active: true))
        #expect(WatchIntentWindow.isLocalFixture(UUID(uuidString: "150BE0AE-CB82-4E11-A338-2E378D9CCA9F")!))
        let allowed = ["exclusiveConfigured", "activationFailed", "activationRefused"]
        let diagnostics = try #require(Receipt.snapshot(trial, at: now) { key in
            allowed.contains(key) || key == "activationError" ? now : nil
        })
        #expect(Set(diagnostics.keys) == Set(allowed + ["revision", "target", "attemptEnded"]))
    }
    #endif

    #if WAXJOT_RECOVERY_TRIAL
    @Test func preInputWaitReportsOnlyKnownStagesForTheSameBooking() throws {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        var plan = appointment(240)
        plan.id = WatchIntentWindow.meeting
        plan.fiveMinuteWatchStandby = true
        plan.end = plan.start.addingTimeInterval(12)
        for outcome in ["inputGateSettled", "inputGateUnsettled"] {
            let report = try #require(Receipt.snapshot(plan, at: now) {
                ["gateCallbacks", "inputGateWaiting", outcome, "pendingContent"].contains($0) ? now : nil
            })
            #expect(Set(report.keys) == ["revision", "target", "attemptEnded",
                                         "gateCallbacks", "inputGateWaiting", outcome])
            #expect(Receipt.accepts(report, target: plan.start, revision: plan.revision))
            #expect(!Receipt.accepts(report, target: plan.start, revision: now))
        }
    }

    @Test func refusalReportDistinguishesPendingDeliveryFromInvalidPlans() throws {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        var plan = appointment(240)
        plan.id = WatchIntentWindow.meeting
        plan.fiveMinuteWatchStandby = true
        plan.end = plan.start.addingTimeInterval(12)
        for reason in WatchIntentWindow.Hold.allCases {
            let report = try #require(Receipt.snapshot(plan, at: now) {
                ["intentInvalidated", reason.rawValue, "meetingName"].contains($0) ? now : nil
            })
            #expect(Set(report.keys) == ["target", "revision", "attemptEnded", "intentInvalidated", reason.rawValue])
            #expect(Receipt.accepts(report, target: plan.start, revision: plan.revision))
            #expect(reason.canSettle == ["gateCallbacks", "gateContent", "gateActivating"].contains(reason.rawValue))
        }
        #expect(WatchIntentWindow.isLocalFixture(UUID(uuidString: "D6AC6050-F006-4815-8496-9ABD523073F8")!))
    }

    @Test func onlyAConfirmedRefusalMayRecoverAndOnlyOnce() throws {
        var plan = appointment(275)
        plan.id = WatchIntentWindow.meeting
        plan.end = plan.start.addingTimeInterval(12)
        plan.fiveMinuteWatchStandby = true
        let idx = LibraryIndex(presets: [plan])
        for kind in [TrialRecovery.Refusal.activation, .timer] {
            var state = TrialRecovery(plan, refusal: kind)
            let bytes = try JSONEncoder().encode(state)
            state = try JSONDecoder().decode(TrialRecovery.self, from: bytes)
            func claim(_ active: Bool, index: LibraryIndex, at time: Date) -> Bool {
                state.take(plan, active: active, in: index, at: time)
            }
            #expect(!claim(false, index: idx, at: now))
            #expect(!claim(true, index: idx, at: plan.start))
            var changed = plan
            changed.cancelled = true
            #expect(!claim(true, index: LibraryIndex(presets: [changed]), at: now))
            changed = plan
            changed.revision = now
            #expect(!claim(true, index: LibraryIndex(presets: [changed]), at: now))
            #expect(claim(true, index: idx, at: now))
            let consumed = try JSONDecoder().decode(TrialRecovery.self, from: JSONEncoder().encode(state))
            state = consumed
            #expect(!claim(true, index: idx, at: now))
        }
        #expect(WatchIntentWindow.isLocalFixture(UUID(uuidString: "2B91DBC6-CAD4-4256-BF33-45270B9EB448")!))
    }
    #endif

    @Test func failedTrialDiagnosticIsBoundToTheAppointmentAndCarriesOnlyTimes() throws {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        var trial = appointment(240)
        trial.id = WatchIntentWindow.meeting
        trial.fiveMinuteWatchStandby = true
        trial.end = trial.start.addingTimeInterval(12)
        var events = ["emptyInput": now, "privateName": now, "inputRejected": now,
                      "systemDeactivation": trial.revision.addingTimeInterval(-1)]
        func capture() -> [String: Date]? { Receipt.snapshot(trial, at: now) { events[$0] } }
        let report = try #require(capture())
        #expect(Set(report.keys) == ["target", "revision", "attemptEnded", "emptyInput", "inputRejected"])
        let bytes = try PropertyListEncoder().encode(report)
        let decoded = try PropertyListDecoder().decode([String: Date].self, from: bytes)
        #expect(Receipt.accepts(decoded, target: trial.start, revision: trial.revision))
        #expect(!Receipt.accepts(decoded, target: trial.start, revision: now))
        #expect(!Receipt.accepts(decoded, target: trial.start.addingTimeInterval(1), revision: trial.revision))
        var forged = report
        forged["ready"] = now
        #expect(!Receipt.accepts(forged, target: trial.start, revision: trial.revision))
        forged = report
        forged["attemptEnded"] = trial.start.addingTimeInterval(625)
        #expect(!Receipt.accepts(forged, target: trial.start, revision: trial.revision))
        events["ready"] = now
        #expect(capture() == nil)
        events.removeValue(forKey: "ready")
        trial.cancelled = true
        #expect(capture() == nil)
        trial.cancelled = false
        trial.id = UUID()
        #expect(capture() == nil)
    }

    @Test func failureReceiptCarriesOnlyWhitelistedSetupAndTimerTimes() throws {
        var trial = appointment(200)
        trial.id = WatchIntentWindow.meeting
        trial.fiveMinuteWatchStandby = true
        trial.end = trial.start.addingTimeInterval(12)
        let names: Set<String> = ["deliveryDeferred", "connectivityDeferred", "refreshExited",
            "refreshCancelled", "activationHandled", "activationSucceeded", "activationFailed",
            "activationResumed", "timerCancelled", "timerRouteLost", "timerInterruptedBefore",
            "timerInvoked", "timerReturnedFalse", "timerReturnedTrue", "timerInterruptedAfter"]
        for name in names {
            let receipt = try #require(WatchIntentWindow.FailureReceipt.snapshot(trial, at: now) {
                $0 == name || $0 == "title" ? now : nil
            })
            #expect(Set(receipt.keys) == ["target", "revision", "attemptEnded", name])
        }
    }

    @Test func preClaimDiagnosticIdentifiesWhereTheNamedWakeStopped() throws {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        var trial = appointment(238)
        trial.id = WatchIntentWindow.meeting
        trial.fiveMinuteWatchStandby = true
        trial.end = trial.start.addingTimeInterval(12)
        let known = ["refreshWaitBegan", "refreshWaitReturned", "refreshChecking",
            "refreshRecorderBusy", "refreshPeerPending", "refreshNoCandidate",
            "refreshHandlerEnded", "refreshBeforeClaim", "refreshNoDecision",
            "waitEntered", "waitObservedActivation", "waitObservedContent", "waitRegisteredGroup",
            "waitGroupNotified", "waitTimeout", "waitBeforeYield", "waitAfterYield", "waitSettled"]
        let times = Dictionary(uniqueKeysWithValues: known.map { ($0, now) })
        let report = try #require(Receipt.snapshot(trial, at: now) {
            $0 == "routeName" ? now : times[$0]
        })
        #expect(Set(report.keys) == Set(known + ["target", "revision", "attemptEnded"]))
        #expect(Receipt.accepts(report, target: trial.start, revision: trial.revision))
        #expect(report["refreshExited"] == nil)
        #expect(!Receipt.accepts(report.merging(["routeName": now]) { _, b in b },
                                target: trial.start, revision: trial.revision))
    }

    @Test func sendAtSaveAndReserveOnlyAtTheLocalWatchBoundary() throws {
        for advance: TimeInterval in [2700, 86_400, 90 * 86_400] {
            var trial = appointment(advance)
            trial.id = WatchIntentWindow.meeting
            trial.fiveMinuteWatchStandby = true
            trial.end = trial.start.addingTimeInterval(12)
            let window = trial.watchStandbyStart
            let index = LibraryIndex(presets: [trial])
            func canSend(_ plan: Preset, _ time: Date) -> Bool {
                WatchIntentWindow.maySend(plan, target: trial.start, revision: trial.revision,
                                          released: now, at: time)
            }
            #expect(canSend(trial, now))
            #expect(canSend(trial, window.addingTimeInterval(-0.1)))
            #expect(!canSend(trial, window))
            #expect(!canSend(trial, trial.start))
            #expect(!canSend(trial, now.addingTimeInterval(-1)))
            var changed = trial
            changed.revision = now
            #expect(!canSend(changed, now))
            changed = trial
            changed.cancelled = true
            #expect(!canSend(changed, now))
            changed = trial
            changed.id = UUID()
            #expect(!canSend(changed, now))
            changed = trial
            changed.microphones = .both
            #expect(!canSend(changed, now))
            var planner = WatchPreparation()
            #expect(planner.request(in: index, at: now)?.date == window)
            #expect(planner.claim(in: index, at: window.addingTimeInterval(-0.01)) == nil)
            _ = planner.consumed(in: index, at: window)
            #expect(planner.claim(in: index, at: window) == trial)
            #expect(planner.claim(in: index, at: window) == nil)
        }
    }
    #endif

    @Test func intentTrialYieldsToConflictingAppointmentsAndKeepsTestsLocal() {
        var trial = appointment(290)
        trial.id = WatchIntentWindow.meeting
        trial.end = trial.start.addingTimeInterval(12)
        trial.fiveMinuteWatchStandby = true
        var adjacent = appointment(302)
        var index = LibraryIndex(presets: [trial, adjacent])
        #expect(WatchIntentWindow.permits(trial, in: index, at: now))
        adjacent.start = trial.start.addingTimeInterval(10)
        index.presets = [trial, adjacent]
        #expect(!WatchIntentWindow.permits(trial, in: index, at: now))
        index.presets[1].cancelled = true
        #expect(WatchIntentWindow.permits(trial, in: index, at: now))
        let track = RecordingTrack(id: UUID(), mic: .watch, started: now, duration: 12, fileName: "fixture.aac")
        var row = Meeting(title: "Synthetic test", started: now, tracks: [track], pendingWork: .transcribe(nil))
        let setup = ProcessingSetup(voice: .transcribe, notes: .plan,
                                    origin: URL(string: "https://audio.example.chatgpt.site")!,
                                    automaticSince: now, siteID: UUID())
        #expect(setup.permits(row))
        row.id = trial.id
        #expect(!setup.permits(row))
        row.id = UUID(uuidString: "B3E9C54C-AE72-49F6-BAE8-6495BCEFF1C5")!
        #expect(!setup.permits(row))
        row.id = UUID(uuidString: "818A4568-3B83-4E76-A287-A05423714CFD")!
        #expect(!setup.permits(row))
        row.id = UUID(uuidString: "5EA4F480-3CD0-4F0D-8D92-6317E3AE514C")!
        #expect(!setup.permits(row))
        row.id = UUID(uuidString: "A15C5B91-E7F5-4B9F-97EF-174F267CF0B0")!
        #expect(!setup.permits(row))
        row.id = UUID(uuidString: "122B59E4-7601-4758-9172-673489330568")!
        #expect(!setup.permits(row))
    }

    #if WAXJOT_INPUT_RETRY
    #if WAXJOT_ASYNC_ACTIVATION
    @Test func suspendedWatchCanUseRemainingTimeInTheFiveMinuteWindow() {
        // Replay Build 32's observed gaps. Neither a slow initial return
        // nor a suspension needs to invalidate a still-current booking.
        let remaining = 269.545
        let budget = WatchActivation.allowance(remaining: remaining)
        #expect(budget > 43.689 && budget < remaining)
        var retry = WatchInputRetry()
        #expect(retry.next(.empty, eligible: true, remaining: 225.852) == .wait(100))
        #expect(retry.next(.empty, eligible: true, remaining: 225.721) == .wait(250))
        #expect(retry.next(.builtIn, eligible: true, remaining: 117.306) == .commit)
        #expect(WatchActivation.allowance(remaining: 0.1) == 0)
        #expect(WatchActivation.allowance(remaining: .nan) == 0)
        #expect(WatchActivation.allowance(remaining: 301) == 0)
    }

    @MainActor @Test func onlyASuccessfulOnTimeActivationCanProceed() async {
        let gate = WatchActivation()
        for (ok, code, expected) in [(true, 0, WatchActivation.Outcome.active),
                                     (false, 0, .refused(0)), (false, 1, .refused(1))] {
            let result = await gate.request(timeout: .seconds(1), start: { done in
                done(ok, code)
            }, late: { Issue.record("Unexpected late completion") })
            #expect(result.outcome == expected)
            #expect(result.callback != nil)
        }
    }

    @MainActor @Test func lateAudioSuccessIsReleasedOnceAndNeverArms() async throws {
        let gate = WatchActivation()
        var callback: WatchActivation.Callback?
        var count = 0
        let result = await gate.request(timeout: .milliseconds(15), start: { callback = $0 },
                                        late: { count += 1 })
        #expect(result.outcome == .timeout)
        #expect(result.callback == nil)
        #expect(count == 0)
        let overlap = await gate.request(timeout: .seconds(1), start: { _ in
            Issue.record("An unresolved activation must prevent a second one")
        }, late: {})
        #expect(overlap.outcome == .cancelled)
        let reply = try #require(callback)
        reply(true, 0)
        reply(true, 0)
        for _ in 0..<100 where count == 0 { await Task.yield() }
        #expect(count == 1)
        let next = await gate.request(timeout: .seconds(1), start: { $0(true, 0) }, late: {})
        #expect(next.outcome == .active)
    }

    @MainActor @Test func manualPreemptionWhileActivatingCannotEndNewRecording() async throws {
        let gate = WatchActivation()
        var callback: WatchActivation.Callback?
        var newerRecording = false
        var releases = 0
        let result = await gate.request(timeout: .seconds(1), start: { done in
            callback = done
            gate.cancel()
            newerRecording = true
        }, late: {
            if !newerRecording { releases += 1 }
        })
        #expect(result.outcome == .cancelled)
        let reply = try #require(callback)
        reply(true, 0)
        for _ in 0..<50 { await Task.yield() }
        #expect(releases == 0)
        #expect(newerRecording)
    }
    #endif

    @Test func missingWatchInputGetsABoundedRetryBeforeTheStart() {
        var trial = WatchInputRetry()
        #expect(trial.next(.empty, eligible: true, remaining: 5) == .wait(100))
        #expect(trial.next(.empty, eligible: true, remaining: 4.9) == .wait(250))
        #expect(trial.next(.builtIn, eligible: true, remaining: 4.65) == .commit)
        #expect(trial.next(.builtIn, eligible: true, remaining: 4.64) == .abort)
        var empty = WatchInputRetry()
        var calls = 0
        var pauses = 0
        for _ in 0..<20 {
            switch empty.next(.empty, eligible: true, remaining: 210) {
            case .refresh: calls += 1
            case let .wait(delay): pauses += delay
            case .abort: break
            case .commit: Issue.record("Cannot commit an empty input")
            }
        }
        #expect(calls == 1)
        #expect(pauses > 1000 && pauses <= 6000)
        #expect(empty.next(.builtIn, eligible: true, remaining: 180) == .abort)
    }

    @Test func retryCannotArmWithAnExternalMicStalePlanInterruptionOrLateWake() {
        for input in [WatchInputRetry.Source.empty, .builtIn, .other] {
            for time in [0.0, -1, 0.05, .infinity, .nan] {
                var retry = WatchInputRetry()
                #expect(retry.next(input, eligible: true, remaining: time) == .abort)
            }
            var cancelled = WatchInputRetry()
            #expect(cancelled.next(.empty, eligible: true, remaining: 50) == .wait(100))
            #expect(cancelled.next(input, eligible: false, remaining: 49) == .abort)
            #expect(cancelled.next(.builtIn, eligible: true, remaining: 48) == .abort)
        }
        var other = WatchInputRetry()
        #expect(other.next(.other, eligible: true, remaining: 60) == .abort)
        #expect(other.next(.builtIn, eligible: true, remaining: 60) == .abort)
        var good = WatchInputRetry()
        #expect(good.next(.builtIn, eligible: true, remaining: 60) == .commit)
    }
    #endif

    @Test func recordingIntentChecksTheClaimedBookingAgainAfterSuspension() {
        var p = appointment(45 * 60)
        p.id = WatchIntentWindow.meeting
        p.end = p.start.addingTimeInterval(12)
        p.fiveMinuteWatchStandby = true
        let open = p.start.addingTimeInterval(-300)
        let index = LibraryIndex(presets: [p])
        func admits(_ date: Date, current: LibraryIndex? = nil) -> Bool {
            WatchIntentWindow.permits(p, in: current ?? index, at: date)
        }
        #expect(!admits(open.addingTimeInterval(-0.01)))
        #expect(admits(open))
        #expect(admits(open.addingTimeInterval(96.4)))
        #expect(!admits(p.start))
        #expect(!admits(p.end))
        var changed = p
        changed.revision = open
        #expect(!admits(open, current: LibraryIndex(presets: [changed])))
        var cancelled = p
        cancelled.cancelled = true
        #expect(!admits(open, current: LibraryIndex(presets: [cancelled])))
        var alternate = p
        alternate.end = p.end.addingTimeInterval(1)
        #expect(!WatchIntentWindow.permits(alternate, in: LibraryIndex(presets: [alternate]), at: open))
        var unrelated = p
        unrelated.id = UUID()
        #expect(!WatchIntentWindow.permits(unrelated, in: LibraryIndex(presets: [unrelated]), at: open))
        var terminal = index
        terminal.finished.insert(p.id)
        #expect(!admits(open, current: terminal))
    }
    #endif

    @Test func fiveMinuteWatchTrialStaysIdleUntilItsRequestedWake() throws {
        var slot = appointment(45 * 60)
        slot.fiveMinuteWatchStandby = true
        let index = LibraryIndex(presets: [slot])
        let boundary = now.addingTimeInterval(40 * 60)
        var policy = WatchPreparation()
        #expect(slot.usesFiveMinuteWatchStandby)
        #expect(slot.watchStandbyStart == boundary)
        #expect(slot.preparationStart(on: .phone) == nil)
        #expect(policy.request(in: index, at: now)?.date == boundary)
        let early = boundary.addingTimeInterval(-1)
        #expect(!slot.watchMayPrepare(at: early, in: index))
        #expect(policy.claim(in: index, at: early) == nil)
        #expect(policy.claim(in: index, at: boundary) == slot)
        #expect(policy.claim(in: index, at: boundary) == nil)
        let notices = ReminderAlert.preparationNotices([slot], in: index, at: now)
        #expect(notices[slot.id]?.fire == slot.start.addingTimeInterval(-120))
        #expect(ReminderAlert.preparationNotices([slot], in: index, readyWatch: slot, at: boundary).isEmpty)
        let encoded = try JSONEncoder().encode(slot)
        let restored = try JSONDecoder().decode(Preset.self, from: encoded)
        #expect(restored == slot)
    }

    @Test func fiveMinuteWatchTrialCannotChangeOtherBookingsOrReuseEarlierConsent() throws {
        let regular = appointment(2700)
        let encoded = try JSONEncoder().encode(regular)
        let legacy = try JSONDecoder().decode(Preset.self, from: encoded)
        #expect(legacy.fiveMinuteWatchStandby == nil)
        #expect(legacy.watchStandbyStart == regular.start.addingTimeInterval(-3600))
        #expect(ReminderAlert(preparing: legacy)?.fire == legacy.start.addingTimeInterval(-600))
        var trial = regular
        trial.fiveMinuteWatchStandby = true
        #expect(!regular.watchMayPrepare(at: now, in: LibraryIndex(presets: [trial])))
        trial.revision = now
        #expect(!trial.keepsReservation(of: regular))
        func optsIn(_ edit: (inout Preset) -> Void) -> Bool {
            var copy = trial
            edit(&copy)
            return copy.usesFiveMinuteWatchStandby
        }
        #expect(!optsIn { $0.microphones = nil })
        #expect(!optsIn { $0.microphones = .both })
        #expect(!optsIn { $0.microphones = .phone })
        #expect(!optsIn { $0.iPhoneBackup = true })
        #expect(!optsIn { $0.calendarStart = true })
        #expect(!optsIn { $0.reserveOnSave = true })
        #expect(!optsIn { $0.prepareEarly = false })
        #expect(!optsIn { $0.fiveMinuteWatchStandby = false })
    }

    @Test func aPreparedWatchTimerPassesItsSessionToTheNextBookedWatchMeeting() {
        let first = appointment()
        let second = appointment(2 * 86_400 + 948)
        let later = appointment(2 * 86_400 + 2100)
        var index = LibraryIndex(presets: [later, second, first])
        index.finished.insert(first.id)
        let saved = first.end.addingTimeInterval(0.2)
        #expect(index.followingWatchTimer(after: first.id, endedAt: first.end, now: saved) == second)
    }

    @Test func retryAfterThreeSuccessfulWatchRecordingsUsesOnlyTheFourthBooking() throws {
        let slots = [0, 312, 1524, 4236].map { seconds -> Preset in
            var slot = appointment(TimeInterval(seconds))
            slot.end = slot.start.addingTimeInterval(12)
            return slot
        }
        var index = LibraryIndex(presets: slots.reversed())
        var policy = WatchPreparation()
        let setup = now.addingTimeInterval(-260)
        policy.markAttempted(slots[0])
        let initial = policy.request(in: index, occupiedUntil: slots[0].end, at: setup)
        #expect(initial?.id == slots[1].id && initial?.date == slots[0].end)
        for i in 1...3 {
            let previous = slots[i-1], next = slots[i]
            let callback = previous.end.addingTimeInterval(i == 3 ? 9.905 : 0.06)
            index.finished.insert(previous.id)
            #expect(index.followingWatchTimer(after: previous.id, endedAt: previous.end, now: callback) == next)
            #expect(policy.claim(in: index, at: callback) == next)
            if i < 3 {
                policy.markAttempted(next)
                let wake = policy.request(in: index, occupiedUntil: next.end, at: callback)
                #expect(wake?.id == slots[i+1].id && wake?.date == next.end)
            } else {
                policy.deferFailedHandoff(next, at: callback)
                #expect(policy.request(in: index, at: callback) == nil)
                let delivered = callback.addingTimeInterval(0.166)
                let offer = policy.consumed(in: index, at: delivered)
                let retry = try #require(offer)
                #expect(policy.claim(in: index, at: delivered, retry: retry) == slots[3])
                policy.markAttempted(slots[3])
                #expect(policy.request(in: index, occupiedUntil: slots[3].end, at: delivered) == nil)
                #expect(policy.claim(in: index, at: delivered) == nil)
            }
        }
    }

    @Test func onlyTheExistingRefreshCanRetryAFailedFortyFiveMinuteHandoff() throws {
        // Two 12-second bookings. The recorder failed 9.905 s after the
        // first deadline, just before the refresh due at that deadline.
        var first = appointment(-12), next = appointment(45 * 60)
        first.end = now
        next.end = next.start.addingTimeInterval(12)
        let failed = now.addingTimeInterval(9.905), delivered = now.addingTimeInterval(10.071)
        let later = appointment(9000)
        var index = LibraryIndex(presets: [next, later, first])
        var plan = WatchPreparation()
        plan.markAttempted(first)
        let pending = plan.request(in: index, occupiedUntil: now, at: first.start)
        let wake = try #require(pending)
        #expect(wake.id == next.id && wake.date == now)
        index.finished.insert(first.id)
        #expect(index.followingWatchTimer(after: first.id, endedAt: now, now: failed) == next)
        #expect(plan.claim(in: index, at: failed) == next)
        plan.deferFailedHandoff(next, at: failed)
        #expect(plan.request(in: index, at: failed) == nil)
        #expect(plan.claim(in: index, at: delivered) == nil)
        let refresh = plan.consumed(in: index, at: delivered)
        let retry = try #require(refresh)
        #expect(retry == next)
        #expect(plan.claim(in: index, at: delivered) == nil)
        #expect(plan.claim(in: index, at: delivered, retry: retry) == next)
        #expect(plan.claim(in: index, at: delivered, retry: retry) == nil)
        plan.deferFailedHandoff(next, at: delivered)
        #expect(plan.consumed(in: index, at: delivered) == nil)
        #expect(plan.request(in: index, at: delivered)?.id == later.id)
    }

    @Test func aWakeSpentBeforeHandoffCannotBeReused() throws {
        let next = appointment(2700), index = LibraryIndex(presets: [next])
        var plan = WatchPreparation()
        let end = now.addingTimeInterval(12)
        let wake = plan.request(in: index, occupiedUntil: end, at: now)
        #expect(wake?.date == end)
        // A is still closing. The named refresh is gone before B needs it.
        #expect(plan.consumed(in: index, occupiedUntil: end, at: end) == nil)
        let failed = end.addingTimeInterval(1)
        #expect(plan.claim(in: index, at: failed) == next)
        plan.deferFailedHandoff(next, at: failed)
        #expect(plan.request(in: index, at: failed) == nil)
        #expect(plan.consumed(in: index, at: failed) == nil)
    }

    @Test func foregroundTakesOverEvenIfItDoesNotArmTheNextTimer() throws {
        let next = appointment(2700), index = LibraryIndex(presets: [next])
        var plan = WatchPreparation()
        let due = now.addingTimeInterval(3)
        #expect(plan.request(in: index, at: now) != nil)
        #expect(plan.claim(in: index, at: due) == next)
        plan.deferFailedHandoff(next, at: due)
        var draining = plan
        let received = draining.consumed(in: index, at: due)
        let retry = try #require(received)
        draining.enteredForeground()
        #expect(draining.claim(in: index, at: due, retry: retry) == nil)
        plan.enteredForeground()
        #expect(plan.consumed(in: index, at: due) == nil)
        #expect(plan.claim(in: index, at: due) == nil)
    }

    @Test func handoffRetryCannotCreateAWakeOrOutliveItsBooking() throws {
        let next = appointment(2700)
        let index = LibraryIndex(presets: [next])
        let due = now.addingTimeInterval(3)
        var noWake = WatchPreparation()
        #expect(noWake.claim(in: index, at: now) == next)
        noWake.deferFailedHandoff(next, at: now)
        #expect(noWake.request(in: index, at: now) == nil)
        #expect(noWake.consumed(in: index, at: due) == nil)
        var saved = WatchPreparation()
        let request = saved.request(in: index, at: now)
        let wake = try #require(request)
        #expect(saved.claim(in: index, at: due) == next)
        var rejected = saved
        rejected.deferFailedHandoff(next, at: due)
        rejected.rejected(wake)
        #expect(rejected.consumed(in: index, at: due) == nil)
        // Refusals, interruptions and successful timers do not refund an attempt.
        var ended = saved
        #expect(ended.consumed(in: index, at: due) == nil)
        saved.deferFailedHandoff(next, at: due)
        var ready = saved
        ready.markAttempted(next)
        #expect(ready.consumed(in: index, at: due) == nil)
        var expired = saved
        #expect(expired.consumed(in: index, at: next.start) == nil)
        var suppressed = saved
        #expect(suppressed.consumed(in: index, excluding: [next.id], at: due) == nil)
        let refresh = saved.consumed(in: index, at: due)
        let retry = try #require(refresh)
        func cannotClaim(_ edit: (inout LibraryIndex) -> Void) -> Bool {
            var copy = saved, changed = index
            edit(&changed)
            return copy.claim(in: changed, at: due, retry: retry) == nil &&
                copy.claim(in: index, at: due, retry: retry) == nil
        }
        #expect(cannotClaim { $0.presets[0].revision = now })
        #expect(cannotClaim { $0.presets[0].start.addTimeInterval(1) })
        #expect(cannotClaim { $0.presets[0].end.addTimeInterval(1) })
        #expect(cannotClaim { $0.presets[0].cancelled = true })
        #expect(cannotClaim { $0.presets[0].iPhoneBackup = true })
        #expect(cannotClaim { $0.deleted.insert(next.id) })
        #expect(cannotClaim { $0.requestStop(next.id) })
        #expect(cannotClaim { $0.presets.append(appointment(2400)) })
        #expect(saved.claim(in: index, excluding: [next.id], at: due, retry: retry) == nil)
    }

    @Test func bothReservationsMustBeExplicitWatchOnlyEarlyTimers() {
        let first = appointment(600)
        let second = appointment(1560)
        for position in 0...1 {
            var index = LibraryIndex(presets: [first, second])
            func accepts(_ change: (inout Preset) -> Void) -> Bool {
                index.presets[position] = position == 0 ? first : second
                change(&index.presets[position])
                return index.followingWatchTimer(after: first.id, endedAt: first.end, now: first.end) != nil
            }
            #expect(!accepts { $0.microphones = nil })
            #expect(!accepts { $0.microphones = .phone })
            #expect(!accepts { $0.microphones = .both })
            #expect(!accepts { $0.prepareEarly = false })
            #expect(!accepts { $0.iPhoneBackup = true })
            #expect(!accepts { $0.calendarStart = true })
            #expect(!accepts { $0.reserveOnSave = true })
        }
    }

    @Test func phoneWaitsForWatchHandoffBeforeWarningThatTheSecondTimerIsMissing() throws {
        let first = appointment(600)
        let second = appointment(1548)
        let booked = [second, first]
        var phone = LibraryIndex(presets: booked).scheduled(for: .phone)
        let waiting = ReminderAlert.preparationNotices(booked, in: phone, readyWatch: first, at: now)
        let warning = try #require(waiting[second.id])
        #expect(warning.fire == first.end.addingTimeInterval(5))
        #expect(warning.command.needs == .watch)
        phone.finished.insert(first.id)
        let missed = ReminderAlert.preparationNotices(booked, in: phone, keeping: waiting, at: first.end)
        #expect(missed[second.id] == warning)
        let ready = ReminderAlert.preparationNotices(booked, in: phone, readyWatch: second,
                                                     keeping: waiting, at: first.end)
        #expect(ready.isEmpty)
    }

    @Test func handoffNoticesAgreeWithFullQueueIncludingOverlapAndStop() {
        let timers = (0..<100).map { appointment(7200 + Double($0) * 1200) }
        let end = timers[60].end
        var conflict = appointment(end.timeIntervalSince(now) - 80)
        conflict.end = end.addingTimeInterval(240)
        for overlap in [false, true] {
            var planned = timers
            if overlap { planned.append(conflict) }
            planned[11].iPhoneBackup = true
            planned[20].microphones = .both
            planned[35].prepareEarly = false
            planned[40].reserveOnSave = true
            planned[47].fiveMinuteWatchStandby = true
            let sorted = planned.sorted { $0.start < $1.start }
            var queue = LibraryIndex(presets: sorted)
            queue.requestStop(timers[80].id)
            let phone = queue.scheduled(for: .phone)
            let actual = ReminderAlert.preparationNotices(Array(sorted.reversed()), in: phone, at: now)
            for (first, next) in zip(sorted, sorted.dropFirst()) {
                let check = first.end.addingTimeInterval(5)
                let gap = next.start.timeIntervalSince(check)
                let handoff = queue.followingWatchTimer(after: first.id, endedAt: first.end, now: first.end)
                let expected = (15..<600).contains(gap) && handoff == next ? check : nil
                if let reminder = actual[next.id], reminder.command.watchLocal {
                    let nominal = next.start.addingTimeInterval(-next.watchAlertLeadTime)
                    // Even if these two plans cannot share an audio session,
                    // don't chime inside a recording or its closeout grace.
                    let available = sorted.filter { $0.start < next.start && !queue.finished.contains($0.id) }
                        .map(\.end).max()?.addingTimeInterval(5) ?? .distantPast
                    #expect(reminder.command.checkFire == reminder.fire)
                    #expect(reminder.fire == max(nominal, available))
                    if let expected { #expect(reminder.fire == max(nominal, expected)) }
                } else {
                    #expect(actual[next.id]?.command.checkFire == expected)
                }
            }
        }
    }

    @Test func droppingTheFirstMeetingCannotEraseAnImminentSecondWatchWarning() throws {
        var first = appointment(600)
        let second = appointment(1520)
        let phone = LibraryIndex()
        let waiting = ReminderAlert.preparationNotices([first, second], in: phone, at: now)
        let warning = try #require(waiting[second.id])
        #expect(warning.fire == second.start.addingTimeInterval(-15))
        first.cancelled = true
        let late = ReminderAlert.preparationNotices([first, second], in: phone, keeping: waiting,
                                                    at: second.start.addingTimeInterval(-18))
        #expect(late[second.id]?.fire == warning.fire)
    }

    @Test func aColdLaunchKeepsTheOnlyPendingWatchWarningAfterCancellingThePriorMeeting() throws {
        var first = appointment(600)
        let second = appointment(1520)
        let phone = LibraryIndex()
        let notices = ReminderAlert.preparationNotices([first, second], in: phone, at: now)
        let warning = try #require(notices[second.id])
        first.cancelled = true
        let restart = second.start.addingTimeInterval(-17)
        let restored = ReminderAlert.preparationNotices([first, second], in: phone, at: restart)
        let update = ReminderUpdate(alerts: [:], notices: restored, pending: [warning.command],
                                    delivered: [], now: restart)
        #expect(update.removePending.isEmpty)
        #expect(update.missing.isEmpty)
        let current = try #require(restored[second.id])
        #expect(!current.accepts(warning.command, at: restart))
        #expect(current.accepts(warning.command, at: warning.fire))
    }

    @Test func aColdLaunchDiscardsSupersededOrInvalidWatchHandoffWarnings() throws {
        let first = appointment(600)
        let second = appointment(1520)
        let phone = LibraryIndex()
        let notices = ReminderAlert.preparationNotices([first, second], in: phone, at: now)
        let warning = try #require(notices[second.id])
        let restart = second.start.addingTimeInterval(-17)

        func withdrawn(_ booking: Preset, pending: ReminderAlert.Command, phoneReady: Bool = false) -> Bool {
            let restored = ReminderAlert.preparationNotices([booking], in: phone,
                readyPhone: phoneReady ? booking : nil, at: restart)
            return ReminderUpdate(alerts: [:], notices: restored, pending: [pending], delivered: [],
                                  now: restart).removePending == [warning.identifier]
        }

        var edited = second
        edited.revision = now
        #expect(withdrawn(edited, pending: warning.command))
        var cancelled = second
        cancelled.cancelled = true
        #expect(withdrawn(cancelled, pending: warning.command))
        var tooLate = warning.command
        tooLate.checkFire = second.start.addingTimeInterval(-14)
        #expect(withdrawn(second, pending: tooLate))
        // A dual recording can also need only the Watch. It cannot hand off.
        var both = second
        both.microphones = .both
        #expect(withdrawn(both, pending: warning.command, phoneReady: true))
    }

    @Test func aColdLaunchAtTheWatchWarningDeadlineKeepsAnInFlightSaveGraceWarning() throws {
        let first = appointment(600)
        var second = appointment(1520)
        second.revision = second.start.addingTimeInterval(-45)
        let phone = LibraryIndex()
        let notices = ReminderAlert.preparationNotices([first, second], in: phone, at: second.revision)
        let warning = try #require(notices[second.id])
        let restored = ReminderAlert.preparationNotices([second], in: phone, at: warning.fire)
        let update = ReminderUpdate(alerts: [:], notices: restored, pending: [warning.command],
                                    delivered: [], now: warning.fire)
        #expect(update.removePending.isEmpty)
        #expect(update.missing.isEmpty)
    }

    @Test func watchHandoffHonorsRealEndAndStandbyBoundaries() {
        let first = appointment(600)
        func mayContinue(gap: TimeInterval, delay: TimeInterval = 0, endChange: TimeInterval = 0) -> Bool {
            let next = appointment(1500 + gap)
            let index = LibraryIndex(presets: [first, next])
            return index.followingWatchTimer(after: first.id, endedAt: first.end.addingTimeInterval(endChange),
                                              now: first.end.addingTimeInterval(delay)) != nil
        }
        #expect(mayContinue(gap: 3600))
        #expect(!mayContinue(gap: 3601, delay: 2))
        #expect(!mayContinue(gap: 86_400))
        #expect(!mayContinue(gap: 48, delay: -1))
        #expect(!mayContinue(gap: 48, delay: 30))
        #expect(!mayContinue(gap: 10, delay: 10))
        #expect(!mayContinue(gap: 48, delay: 5, endChange: 5))
    }

    @Test func cancelledAndCompletedWatchBookingsAreSkippedWithoutAcceptingDuplicates() {
        let first = appointment(600)
        let next = appointment(1548)
        let later = appointment(2600)
        var index = LibraryIndex(presets: [first, next, later])
        func selected() -> Preset? {
            index.followingWatchTimer(after: first.id, endedAt: first.end, now: first.end)
        }
        index.presets[1].cancelled = true
        #expect(selected() == later)
        index.presets[1] = next
        index.requestStop(next.id)
        #expect(selected() == later)
        index = LibraryIndex(presets: [first, next, later], deleted: [next.id])
        #expect(selected() == later)
        index = LibraryIndex(meetings: [Meeting(id: next.id, title: next.title)], presets: [first, next])
        #expect(selected() == nil)
        index = LibraryIndex(presets: [first, next])
        index.requestStop(first.id)
        #expect(selected() == nil)
    }

    @Test func overlappingWatchBookingsAndTightGapsKeepTheirEarlyWarnings() throws {
        let first = appointment(600)
        let next = appointment(1548)
        let conflict = appointment(1700, mic: .both)
        let tight = appointment(1519)
        let index = LibraryIndex(presets: [first, next, conflict])
        #expect(index.followingWatchTimer(after: first.id, endedAt: first.end, now: first.end) == nil)
        for bookings in [[first, next, conflict], [first, tight]] {
            let phone = LibraryIndex(presets: bookings).scheduled(for: .phone)
            let notices = ReminderAlert.preparationNotices(bookings, in: phone, readyWatch: first, at: now)
            let warning = try #require(notices[bookings[1].id])
            #expect(warning.fire == bookings[1].start.addingTimeInterval(-600))
            #expect(warning.command.checkFire == nil)
        }
    }

    @Test func statusQueriesDoNotClaimUntilPendingChangesDrain() {
        var wake = WatchPreparation()
        let original = appointment(3600)
        var index = LibraryIndex(presets: [original])
        #expect(wake.candidate(in: index, at: now.addingTimeInterval(-0.01)) == nil)
        for _ in 0..<3 {
            #expect(wake.candidate(in: index, at: now) == original)
            #expect(!wake.hasAttempted(original))
        }
        var cancelled = original
        cancelled.cancelled = true
        cancelled.revision = now.addingTimeInterval(1)
        let applied = index.merge(cancelled)
        let replayed = index.merge(original)
        #expect(applied)
        #expect(!replayed)
        #expect(wake.claim(in: index, at: now.addingTimeInterval(2)) == nil)
        #expect(!wake.hasAttempted(original))
    }

    @Test func statusAndRefreshShareOneDecisionForTheCurrentRevision() {
        var wake = WatchPreparation()
        var meeting = appointment(1800)
        var index = LibraryIndex(presets: [meeting])
        #expect(wake.candidate(in: index, at: now) == meeting)
        meeting.prepareEarly = false
        meeting.revision = now
        let withdrew = index.merge(meeting)
        #expect(withdrew)
        #expect(wake.claim(in: index, at: now) == nil)
        meeting.prepareEarly = true
        meeting.revision = now.addingTimeInterval(1)
        let optedIn = index.merge(meeting)
        #expect(optedIn)
        let checked = now.addingTimeInterval(2)
        #expect(wake.claim(in: index, excluding: [meeting.id], at: checked) == nil)
        #expect(wake.claim(in: index, at: checked) == meeting)
        wake.consumed(in: index, at: checked)
        #expect(wake.candidate(in: index, at: checked) == nil)
        #expect(wake.claim(in: index, at: checked) == nil)
    }

    @Test func daysAheadIsOneWakeAndNeverEarlyAudio() throws {
        var plan = WatchPreparation()
        let p = appointment()
        let index = LibraryIndex(presets: [p])
        let boundary = p.start.addingTimeInterval(-3600)
        let pending = plan.request(in: index, at: now)
        let wake = try #require(pending)
        #expect(wake.date == boundary)
        #expect(plan.request(in: index, at: now.addingTimeInterval(300)) == nil)
        #expect(plan.claim(in: index, at: boundary.addingTimeInterval(-1)) == nil)
        #expect(!plan.hasAttempted(p))
        #expect(plan.claim(in: index, at: boundary) == p)
        #expect(plan.hasAttempted(p))
        var moved = p
        moved.revision.addTimeInterval(1)
        #expect(!plan.hasAttempted(moved))
        #expect(plan.claim(in: index, at: boundary.addingTimeInterval(5)) == nil)
        #expect(plan.request(in: index, at: boundary.addingTimeInterval(10)) == nil)
    }

    @Test func pendingDeliveryConsumesOneWakeButDoesNotRefuseTheMicrophone() throws {
        var plan = WatchPreparation()
        let first = appointment(3600)
        let second = appointment(14_400, mic: .both)
        let index = LibraryIndex(presets: [second, first])
        let firstWake = plan.request(in: index, at: now)
        #expect(firstWake?.id == first.id)
        plan.consumed(in: index, at: now.addingTimeInterval(2))
        // Waiting for a possible cancellation timed out. Do not poll again
        // in two seconds or turn that timeout into permission for backup.
        let timeout = now.addingTimeInterval(7)
        let followUp = plan.request(in: index, at: timeout)
        let next = try #require(followUp)
        #expect(next.id == second.id)
        #expect(next.date == now.addingTimeInterval(10_800))
        #expect(!plan.hasAttempted(first))
        #expect(plan.request(in: index, at: timeout.addingTimeInterval(10)) == nil)
        // A later connectivity event has actually drained the pending work.
        #expect(plan.claim(in: index, at: timeout.addingTimeInterval(30)) == first)
        #expect(plan.request(in: index, at: timeout.addingTimeInterval(31)) == nil)
    }

    @Test func coldStartAfterSpentRefreshAdvancesAcrossSixMonths() throws {
        let calendar = (1...180).map { day in appointment(Double(day) * 86_400) }
        let phoneOnly = appointment(90_000, mic: .phone)
        let index = LibraryIndex(presets: [phoneOnly] + calendar.reversed())
        var plan = WatchPreparation()
        for (offset, meeting) in calendar.enumerated() {
            let wake = meeting.start.addingTimeInterval(-3600)
            plan.consumed(in: index, at: wake)
            // The process exits before delivery settles. Launching again
            // must preserve B's slot even if A's session never started.
            plan = WatchPreparation(restoring: plan.savedRefresh)
            let restart = wake.addingTimeInterval(5)
            let next = plan.request(in: index, at: restart)
            let later = calendar.dropFirst(offset + 1).first
            try #require(next?.id == later?.id)
            #expect(next?.date == later?.start.addingTimeInterval(-3600))
            #expect(!plan.hasAttempted(meeting))
            #expect(plan.claim(in: index, at: restart) == meeting)
            #expect(plan.request(in: index, occupiedUntil: meeting.end, at: restart) == nil)
        }
    }

    @Test func replacementWithSameTimeAndRevisionDoesNotInheritAnotherMeetingsSpentRefresh() throws {
        let old = appointment(1800)
        let replacement = appointment(1800)
        var planner = WatchPreparation()
        planner.consumed(in: LibraryIndex(presets: [old]), at: now)
        let saved = try #require(planner.savedRefresh)
        var afterRestart = WatchPreparation(restoring: saved)
        let revised = LibraryIndex(presets: [replacement])
        #expect(afterRestart.request(in: revised, at: now)?.id == replacement.id)
        #expect(afterRestart.claim(in: revised, at: now) == replacement)
        // A pre-upgrade record has no ID. Keep protecting the old slot.
        var legacy = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacy["id"] = nil
        var fromLegacy = WatchPreparation(restoring: try JSONSerialization.data(withJSONObject: legacy))
        #expect(fromLegacy.request(in: LibraryIndex(presets: [old]), at: now) == nil)
    }

    @Test func supersededRefreshCannotSpendTheReplacementWake() throws {
        let original = appointment(1800)
        var plan = WatchPreparation()
        var index = LibraryIndex(presets: [original])
        let pending = plan.request(in: index, at: now)
        let stale = try #require(pending)
        var moved = original
        moved.start.addTimeInterval(120)
        moved.end.addTimeInterval(120)
        let edit = index.scheduleEdit(moved, at: now.addingTimeInterval(1))
        let cancellation = try #require(edit.cancelled)
        _ = index.merge(cancellation)
        _ = index.merge(edit.saved)
        // A's callback ran during the change. There was no settled delivery
        // and no recorder decision for its replacement.
        plan.consumed(in: index, at: stale.date)
        let next = plan.request(in: index, at: stale.date.addingTimeInterval(5))
        #expect(next?.id == edit.saved.id)
        #expect(!plan.hasAttempted(edit.saved))
        #expect(!plan.hasAttempted(original))
    }

    @Test func clockRollbackOrAnEditRestoresTheAffectedWakeOnly() throws {
        let first = appointment(1800)
        let later = appointment(14_400)
        var index = LibraryIndex(presets: [later, first])
        var original = WatchPreparation()
        original.consumed(in: index, at: now)
        let saved = try #require(original.savedRefresh)
        var restored = WatchPreparation(restoring: saved)
        #expect(restored.request(in: index, at: now)?.id == later.id)
        let earlier = now.addingTimeInterval(-3600)
        let rolledBack = restored.request(in: index, at: earlier)
        #expect(rolledBack?.id == first.id)
        #expect(rolledBack?.date == now.addingTimeInterval(-1800))
        #expect(restored.request(in: index, at: earlier.addingTimeInterval(1)) == nil)
        var edited = first
        edited.revision = now.addingTimeInterval(30)
        edited.title = "Revised"
        _ = index.merge(edited)
        var reopened = WatchPreparation(restoring: saved)
        let fresh = reopened.request(in: index, at: edited.revision)
        #expect(fresh?.revision == edited.revision)
        #expect(fresh?.id == first.id)
        #expect(reopened.request(in: index, at: edited.revision.addingTimeInterval(1)) == nil)
    }

    @Test func nextWakeSurvivesARefreshWhileThePreviousRecordingRunsLong() throws {
        var plan = WatchPreparation()
        let first = appointment(-600)
        let second = appointment(1800)
        let index = LibraryIndex(presets: [first, second])
        plan.markAttempted(first)
        let pending = plan.request(in: index, at: now)
        let original = try #require(pending)
        #expect(original.id == second.id)
        // The user extended A while recording. Its original calendar end
        // has passed by the time watchOS delivers B's refresh.
        let laterEnd = first.end.addingTimeInterval(900)
        let delivered = original.date.addingTimeInterval(1)
        plan.consumed(in: index, occupiedUntil: laterEnd, at: delivered)
        let followUp = plan.request(in: index, occupiedUntil: laterEnd, at: delivered)
        let next = try #require(followUp)
        #expect(next.id == second.id)
        #expect(next.date == laterEnd)
        #expect(!plan.hasAttempted(second))
        plan.consumed(in: index, at: laterEnd)
        #expect(plan.claim(in: index, at: laterEnd) == second)
        #expect(plan.request(in: index, at: laterEnd) == nil)
    }

    @Test func refusedMicrophoneLeavesOneWakeForTheNextMeeting() throws {
        var plan = WatchPreparation()
        let first = appointment(3600)
        let second = appointment(14_400, mic: .both)
        let index = LibraryIndex(presets: [second, first])
        let firstRequest = plan.request(in: index, at: now)
        let firstWake = try #require(firstRequest)
        #expect(firstWake.id == first.id)
        plan.consumed(in: index, at: firstWake.date)
        // The recorder refused admission. There will be no Stop or foreground
        // event to schedule a later appointment on this device.
        #expect(plan.claim(in: index, at: firstWake.date) == first)
        #expect(plan.claim(in: index, at: firstWake.date.addingTimeInterval(2)) == nil)
        let followUp = plan.request(in: index, at: firstWake.date)
        let next = try #require(followUp)
        #expect(next.id == second.id)
        #expect(next.date == now.addingTimeInterval(10_800))
        #expect(plan.request(in: index, at: now.addingTimeInterval(30)) == nil)
        plan.consumed(in: index, at: next.date)
        #expect(plan.claim(in: index, at: next.date) == second)
    }

    @Test func legacyOrDisabledMeetingCannotHideLaterAutomaticStandby() throws {
        for preference: Bool? in [nil, false] {
            var plan = WatchPreparation()
            var manual = appointment(1200)
            manual.prepareEarly = preference
            let later = appointment(3000)
            let index = LibraryIndex(presets: [later, manual])
            let request = plan.request(in: index, at: now)
            let wake = try #require(request)
            #expect(wake.id == later.id)
            #expect(wake.date.timeIntervalSince(manual.end) >= 0)
            #expect(wake.date < later.start)
            // An unrelated transfer inside the old 90-second window must
            // neither open the legacy microphone nor preempt that meeting.
            #expect(plan.claim(in: index, at: manual.start.addingTimeInterval(-60)) == nil)
            plan.consumed(in: index, at: wake.date)
            #expect(plan.claim(in: index, at: wake.date) == later)
        }
    }

    @Test func refreshRejectionCanRetryWithoutClearingAReplacement() throws {
        var plan = WatchPreparation()
        let later = appointment()
        var index = LibraryIndex(presets: [later])
        let pending = plan.request(in: index, at: now)
        let original = try #require(pending)
        plan.rejected(original)
        let retry = plan.request(in: index, at: now.addingTimeInterval(60))
        #expect(retry?.id == later.id)
        let earlier = appointment(7200)
        index.presets.append(earlier)
        let moved = plan.request(in: index, at: now.addingTimeInterval(100))
        #expect(moved?.id == earlier.id)
        plan.rejected(original)
        #expect(plan.request(in: index, at: now.addingTimeInterval(120)) == nil)
        plan.consumed(in: index, at: now.addingTimeInterval(180))
        #expect(plan.claim(in: index, at: now.addingTimeInterval(180)) == nil)
        let resubmitted = plan.request(in: index, at: now.addingTimeInterval(180))
        #expect(resubmitted?.id == earlier.id)
        #expect(resubmitted?.date == now.addingTimeInterval(3600))
    }

    @Test func staleWakeHonorsCancellationSuppressionAndRetirement() throws {
        let first = appointment(2000)
        let later = appointment(12_000)
        let saved = LibraryIndex(presets: [first, later])
        var cancelled = saved
        cancelled.presets[0].cancelled = true
        var finished = saved
        finished.finished.insert(first.id)
        var deleted = saved
        deleted.deleted.insert(first.id)
        var phoneOnly = saved
        phoneOnly.presets[0].microphones = .phone
        var invalid = saved
        invalid.presets[0].end = first.start
        for index in [cancelled, finished, deleted, phoneOnly, invalid, saved] {
            let excluded: Set<UUID> = index == saved ? [first.id] : []
            var plan = WatchPreparation()
            let submitted = plan.request(in: saved, at: now)
            let wake = try #require(submitted)
            plan.consumed(in: index, excluding: excluded, at: wake.date)
            #expect(plan.claim(in: index, excluding: excluded, at: wake.date) == nil)
            let pending = plan.request(in: index, excluding: excluded, at: wake.date)
            #expect(pending?.id == later.id)
            #expect(pending?.date == now.addingTimeInterval(8400))
        }
    }

    @Test func voluntaryPreemptionAllowsTheLaterMeetingToPrepareAgain() {
        let later = appointment(3500)
        let earlier = appointment(600)
        var plan = WatchPreparation()
        let saved = LibraryIndex(presets: [later])
        #expect(plan.claim(in: saved, at: now) == later)
        plan.releaseForPreemption(later)
        var revised = LibraryIndex(presets: [earlier, later])
        #expect(plan.claim(in: revised, at: now) == earlier)
        revised.finished.insert(earlier.id)
        #expect(plan.request(in: revised, at: earlier.end)?.id == later.id)
        #expect(plan.claim(in: revised, at: earlier.end.addingTimeInterval(5)) == later)
        #expect(plan.claim(in: revised, at: earlier.end.addingTimeInterval(6)) == nil)
        var stale = later
        stale.revision.addTimeInterval(-60)
        plan.releaseForPreemption(stale)
        #expect(plan.claim(in: saved, at: earlier.end.addingTimeInterval(7)) == nil)
        plan.releaseForPreemption(later)
        #expect(plan.claim(in: saved, at: earlier.end.addingTimeInterval(8)) == later)
    }

    @Test func interruptedTimerCannotStartAgainFromUnrelatedDeliveries() {
        var plan = WatchPreparation()
        let meeting = appointment(1800)
        let index = LibraryIndex(presets: [meeting])
        // Foreground preparation succeeded and was then interrupted.
        plan.markAttempted(meeting)
        for offset: TimeInterval in [1, 8, 60, 1200, 1710, 1799] {
            let wake = now.addingTimeInterval(offset)
            plan.consumed(in: index, at: wake)
            #expect(plan.request(in: index, at: wake) == nil)
            #expect(plan.claim(in: index, at: wake) == nil)
        }
        // An explicit foreground retry is still allowed under the saved policy.
        #expect(meeting.watchMayPrepare(at: now.addingTimeInterval(1799), in: index))
    }

    @Test func distantOptInDoesNotOpenBackgroundAudioMoreThanAnHourEarly() throws {
        var plan = WatchPreparation()
        var appointment = appointment(7200, mic: .both)
        appointment.reserveOnSave = true
        let index = LibraryIndex(presets: [appointment])
        #expect(appointment.watchMayPrepare(at: now, in: index))
        #expect(plan.claim(in: index, at: now) == nil)
        let pending = plan.request(in: index, at: now)
        let wake = try #require(pending)
        #expect(wake.date == now.addingTimeInterval(3600))
        plan.consumed(in: index, at: wake.date)
        #expect(plan.claim(in: index, at: wake.date) == appointment)
    }

    @Test func lateDeliveryNeverStartsAnInProgressOrExpiredAppointment() {
        let missed = appointment(900)
        let index = LibraryIndex(presets: [missed])
        for wake in [missed.start, missed.start.addingTimeInterval(1), missed.end] {
            var plan = WatchPreparation()
            _ = plan.request(in: index, at: now)
            plan.consumed(in: index, at: wake)
            #expect(plan.claim(in: index, at: wake) == nil)
            #expect(plan.request(in: index, at: wake) == nil)
        }
    }

    @Test func deferredSystemRefreshIsNotPostponedByUnrelatedReplans() throws {
        var plan = WatchPreparation()
        let meeting = appointment(1800)
        let index = LibraryIndex(presets: [meeting])
        let pending = plan.request(in: index, at: now)
        let wake = try #require(pending)
        // Crossing a preferred date is not proof watchOS dropped a request.
        // Replacing the pending request can push its deadline back again.
        let replanned = plan.request(in: index, at: wake.date.addingTimeInterval(1))
        #expect(replanned == nil)
        plan.consumed(in: index, at: wake.date.addingTimeInterval(5))
        #expect(plan.claim(in: index, at: wake.date.addingTimeInterval(5)) == meeting)
    }

    @Test func shortNoticeInsertionCannotResetAnotherMeetingsFailedAttempt() {
        var plan = WatchPreparation()
        let later = appointment(3000)
        var index = LibraryIndex(presets: [later])
        #expect(plan.claim(in: index, at: now) == later)
        var earlier = appointment(600)
        index.presets.append(earlier)
        #expect(plan.claim(in: index, at: now.addingTimeInterval(10)) == earlier)
        earlier.revision = now.addingTimeInterval(20)
        earlier.cancelled = true
        _ = index.merge(earlier)
        #expect(plan.claim(in: index, at: now.addingTimeInterval(30)) == nil)
        #expect(plan.request(in: index, at: now.addingTimeInterval(30)) == nil)
    }

    @Test func removingBusyMeetingAdvancesThePendingWake() throws {
        var plan = WatchPreparation()
        let active = appointment(-300)
        let next = appointment(1800)
        var index = LibraryIndex(presets: [next, active])
        let deferred = plan.request(in: index, at: now)
        let waiting = try #require(deferred)
        #expect(waiting.id == next.id)
        #expect(waiting.date.timeIntervalSince(active.end) >= 0)
        #expect(plan.claim(in: index, at: now) == nil)
        index.finished.insert(active.id)
        let stop = now.addingTimeInterval(15)
        let replacement = plan.request(in: index, at: stop)
        let earlier = try #require(replacement)
        #expect(earlier.id == next.id)
        #expect(earlier.date < active.end)
        plan.rejected(waiting)
        #expect(plan.request(in: index, at: stop) == nil)
        plan.consumed(in: index, at: earlier.date)
        #expect(plan.claim(in: index, at: earlier.date) == next)
    }

    @Test func savedEditSupersedesWaitingTimerAndIgnoresLateOptIn() throws {
        var plan = WatchPreparation()
        let original = appointment(7200)
        var index = LibraryIndex(presets: [original])
        let pending = plan.request(in: index, at: now)
        let obsolete = try #require(pending)
        var edited = original
        edited.start.addTimeInterval(3600)
        edited.end.addTimeInterval(3600)
        let edit = index.scheduleEdit(edited, at: now.addingTimeInterval(15))
        let cancellation = try #require(edit.cancelled)
        _ = index.merge(edit.saved)
        _ = index.merge(cancellation)
        _ = index.merge(original)
        plan.consumed(in: index, at: obsolete.date)
        #expect(plan.claim(in: index, at: obsolete.date) == nil)
        let resubmitted = plan.request(in: index, at: obsolete.date)
        let wake = try #require(resubmitted)
        #expect(wake.id == edit.saved.id)
        #expect(wake.revision == edit.saved.revision)
        #expect(wake.date == now.addingTimeInterval(7200))
        var withdrawn = edit.saved
        withdrawn.prepareEarly = false
        withdrawn.revision = obsolete.date.addingTimeInterval(10)
        _ = index.merge(withdrawn)
        _ = index.merge(edit.saved)
        plan.consumed(in: index, at: wake.date)
        #expect(plan.claim(in: index, at: wake.date) == nil)
        #expect(plan.request(in: index, at: wake.date) == nil)
    }
}
