import Foundation
import AVFAudio
import os

enum CaptureError: LocalizedError {
    case busy, noPermission, expired, noStorage, fileProtection, session, interrupted, empty, microphoneRoute
    case handoffPreparation
    var errorDescription: String? {
        switch self {
        case .busy: return "Another recording is in progress."
        case .noPermission: return "Allow microphone access in Privacy & Security to record."
        case .expired: return "The scheduled meeting has ended."
        case .noStorage: return "Free some storage on this device before recording."
        case .fileProtection: return "Recording didn’t start. Couldn’t verify file protection. Unlock this device and try again."
        case .session, .handoffPreparation: return "The microphone couldn’t start. Check for an active call."
        case .interrupted: return "Recording interrupted. Check the saved portion."
        case .empty: return "WaxJot couldn't verify any audio."
        case .microphoneRoute: return "Built-in microphone unavailable. Check the audio connection and try again."
        }
    }
}

/// Uses ADTS frames so an interrupted recording can be reopened without a container trailer.
@MainActor
final class Capture: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?
    // Only true during a synchronous transition between two approved
    // native timers. Both recorders own separate, protected audio files.
    private(set) var retainingInput = false
    #if os(watchOS)
    private var hadBuiltInInput = false

    var handoffCanRetry: Bool {
        guard retainingInput, hadBuiltInInput, let interruption, Self.usingDeviceMicrophone,
              AVAudioApplication.shared.recordPermission == .granted else { return false }
        do {
            try interruption.latch.check()
            return true
        } catch { return false }
    }
    #endif

    func closeForHandoff() {
        retainingInput = recorder != nil
        #if os(watchOS)
        hadBuiltInInput = retainingInput && Self.usingDeviceMicrophone
        #endif
        close()
    }

    func endHandoff() {
        guard retainingInput else { return }
        retainingInput = false
        #if os(watchOS)
        hadBuiltInInput = false
        #endif
        if recorder == nil { close() }
    }
    // A single session may span several recorders. Latch a notification
    // on its posting thread before the main actor can arm the next timer.
    private final class InterruptionLatch: Sendable {
        private let began = OSAllocatedUnfairLock(initialState: false)
        func mark() { began.withLock { $0 = true } }
        func check() throws {
            if began.withLock({ $0 }) { throw CaptureError.interrupted }
        }
    }
    private var interruption: (observer: NSObjectProtocol, latch: InterruptionLatch)?
    @discardableResult
    private func observeInterruptions(_ session: AVAudioSession) -> InterruptionLatch {
        let latch = InterruptionLatch()
        let observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: nil
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            latch.mark()
            Task { @MainActor in
                guard let self, self.interruption?.latch === latch else { return }
                self.onEnd?(false)
            }
        }
        interruption = (observer, latch)
        return latch
    }

    #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
    // This lease exists only while waiting for a fresh scheduled Watch input.
    // It never owns an audio file. A manual start may preempt it.
    private var waitingInput: InterruptionLatch?

    #if WAXJOT_LOCAL_REFRESH
    // Valid only during the synchronous preparation closure for this slot.
    private var trialTimerPlan: Preset?
    #if WAXJOT_RECOVERY_TRIAL
    private(set) var trialRefusal: TrialRecovery.Refusal?
    func clearTrialRefusal() { trialRefusal = nil }
    private var recoveringTrial = false
    #endif

    #if WAXJOT_EXCLUSIVE_TRIAL
    // Never persist an error description, a route name, raw logs or the
    // userInfo dictionary. Keep only system codes for this exact test.
    private weak var trialEncoder: AVAudioRecorder?
    private nonisolated static func logTrialError(_ error: NSError, key: String) {
        let kind: String
        switch error.domain {
        case NSOSStatusErrorDomain: kind = "OSStatus"
        case "AVFoundationErrorDomain": kind = "AVFoundation"
        case NSCocoaErrorDomain: kind = "Cocoa"
        case NSPOSIXErrorDomain: kind = "POSIX"
        default: kind = "other"
        }
        var values: [String: Any] = ["domain": kind, "code": error.code]
        if let nested = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           nested.domain == NSOSStatusErrorDomain { values["underlyingStatus"] = nested.code }
        UserDefaults.standard.set(values, forKey: WatchTrialKeys.prefix + key)
    }
    #endif
    #endif

    #if WAXJOT_ASYNC_ACTIVATION
    private let activation = WatchActivation()

    /// Measure callback arrival separately from the actor resuming. A timer
    /// must never inherit a callback from an obsolete request.
    private func requestActivation(_ plan: Preset, refresh: Bool) async throws {
        let session = AVAudioSession.sharedInstance()
        let seconds = WatchActivation.allowance(remaining: plan.start.timeIntervalSinceNow)
        guard seconds > 0 else { throw CaptureError.expired }
        let response = await activation.request(timeout: .seconds(seconds), measured: { arrival, handled, ok in
            #if WAXJOT_LOCAL_REFRESH
            let prefix = refresh ? "reactivation" : "activation"
            WatchDelayLab.first(prefix + (ok ? "Succeeded" : "Failed"), for: plan, at: arrival)
            WatchDelayLab.first(prefix + "Handled", for: plan, at: handled)
            #endif
        }, start: { complete in
            session.activate(options: []) { success, error in
                let detail = error as NSError?
                let status = detail?.domain == NSOSStatusErrorDomain ? detail?.code ?? 0 : 0
                complete(success && error == nil, status)
                #if WAXJOT_LOCAL_REFRESH && WAXJOT_EXCLUSIVE_TRIAL
                if let detail {
                    Self.logTrialError(detail, key: refresh ? "reactivationError" : "activationError")
                }
                #endif
            }
        }, late: { [weak self] in
            guard let self, self.recorder == nil, self.waitingInput == nil,
                  !self.retainingInput, self.interruption == nil else { return }
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                WatchDelayLab.first("lateActivationReleased", for: plan)
            } catch {
                WatchDelayLab.first("lateReleaseFailed", for: plan)
            }
        })
        #if WAXJOT_LOCAL_REFRESH
        WatchDelayLab.first(refresh ? "reactivationResumed" : "activationResumed", for: plan)
        #endif
        if let when = response.callback {
            WatchDelayLab.first(refresh ? "refreshCallback" : "activationCallback", for: plan, at: when)
        }
        switch response.outcome {
        case .active:
            try Task.checkCancellation()
        case .cancelled:
            throw CaptureError.interrupted
        case .timeout:
            WatchDelayLab.first("activationTimedOut", for: plan)
            throw CaptureError.session
        case .refused(let status):
            WatchDelayLab.first("activationRefused", for: plan)
            #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
            trialRefusal = .activation
            #endif
            if status != 0 { throw NSError(domain: NSOSStatusErrorDomain, code: status) }
            throw CaptureError.session
        }
    }
    #endif

    #if WAXJOT_LOCAL_REFRESH && !targetEnvironment(simulator)
    // The callback can report success without a usable input. Distinguish
    // system state changes from app cleanup during this one activation.
    // Never persist a route name, interruption payload, or device identifier.
    @available(watchOS 27, *)
    private func observeTrialActivation(_ session: AVAudioSession, plan: Preset) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        let began = center.addObserver(forName: AVAudioSession.didBecomeActiveNotification,
                                      object: session, queue: nil) { _ in
            WatchDelayLab.first("becameActive", for: plan)
        }
        let ended = center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                      object: session, queue: nil) { note in
            let context = note.userInfo?[AVAudioSession.deactivationContextKey]
                as? AVAudioSession.DeactivationContext
            let source: String
            switch context?.source {
            case .app: source = "appDeactivation"
            case .system: source = "systemDeactivation"
            default: source = "unknownDeactivation"
            }
            WatchDelayLab.first(source, for: plan)
        }
        let changed = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                        object: session, queue: nil) { _ in
            WatchDelayLab.first("routeChanged", for: plan)
        }
        return [began, ended, changed]
    }
    #endif

    func withTrialInput(_ plan: Preset, recovering: Bool = false, eligible: () -> Bool,
                        settleBeforeInput: @MainActor () async -> Bool, prepare: () -> Bool) async -> Bool {
        #if WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH
        trialRefusal = nil
        #endif
        func mark(_ stage: String) {
            if recovering {
                WatchDelayLab.first("recovery" + stage.prefix(1).uppercased() + stage.dropFirst(), for: plan)
            } else {
                WatchDelayLab.first(stage, for: plan)
            }
        }
        var idle: Bool {
            recorder == nil && interruption == nil && !retainingInput && waitingInput == nil && !Task.isCancelled
        }
        // A WatchConnectivity callback may have arrived after the intent's
        // last check. Wait only before owning audio. Never retry an activation.
        guard idle else { mark("inputUnavailable"); return false }
        if !eligible() {
            guard await settleBeforeInput(), idle, eligible() else { mark("inputUnavailable"); return false }
        }
        guard AVAudioApplication.shared.recordPermission == .granted
        else { mark("inputUnavailable"); return false }

        let session = AVAudioSession.sharedInstance()
        #if WAXJOT_LOCAL_REFRESH && !targetEnvironment(simulator)
        var observers = [NSObjectProtocol]()
        if #available(watchOS 27, *) {
            observers = observeTrialActivation(session, plan: plan)
            mark("observingActivation")
        }
        defer {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
        #endif
        let latch = observeInterruptions(session)
        waitingInput = latch
        defer {
            if waitingInput === latch, interruption?.latch === latch, recorder == nil {
                mark("releasingInput")
                close()
                mark("releasedInput")
            }
        }
        var failure = "category"
        do {
            #if WAXJOT_EXCLUSIVE_TRIAL
            // Single-variable comparison with the mixable Watch-only trial.
            try session.setCategory(.playAndRecord, mode: .default, options: [])
            mark("exclusiveConfigured")
            #else
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            mark("mixConfigured")
            #endif
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try latch.check()
            guard !Task.isCancelled, eligible() else { mark("inputInvalidated"); return false }
            failure = "activation"
            mark("activating")
            #if WAXJOT_ASYNC_ACTIVATION
            try await requestActivation(plan, refresh: false)
            #else
            try session.setActive(true)
            #endif
            mark("activated")
            failure = "microphone"
            // The system may suspend an inactive task across a short delay.
            // Bound the number of polls, then re-evaluate the actual deadline
            // and the authoritative schedule whenever we resume.
            let until = ContinuousClock.now.advanced(by: .seconds(max(0, plan.start.timeIntervalSinceNow - 0.1)))
            var policy = WatchInputRetry()
            var retryNumber = 0
            while true {
                guard waitingInput === latch, interruption?.latch === latch, recorder == nil,
                      !Task.isCancelled, eligible(), AVAudioApplication.shared.recordPermission == .granted
                else { mark("inputInvalidated"); return false }
                try latch.check()
                let inputs = session.currentRoute.inputs
                let state: WatchInputRetry.Source = inputs.isEmpty ? .empty :
                    (inputs.allSatisfy { $0.portType == .builtInMic } ? .builtIn : .other)
                switch state {
                case .empty:
                    mark("emptyInput")
                    #if WAXJOT_ASYNC_ACTIVATION && !targetEnvironment(simulator)
                    // Store a route class only, never device names or port IDs.
                    #if WAXJOT_LOCAL_REFRESH
                    if retryNumber == 0 {
                        mark(session.isInputAvailable ? "inputHardwareAvailable" : "inputHardwareUnavailable")
                    }
                    #endif
                    let available = session.availableInputs ?? []
                    if available.contains(where: { $0.portType == .builtInMic }) {
                        mark("builtInAvailable")
                    } else {
                        mark(available.isEmpty ? "noAvailableInputs" : "onlyOtherAvailable")
                    }
                    #endif
                case .builtIn: mark("builtIn")
                case .other: mark("otherInput")
                }
                let valid = ContinuousClock.now < until && !Task.isCancelled && eligible()
                switch policy.next(state, eligible: valid, remaining: plan.start.timeIntervalSinceNow) {
                case .abort:
                    mark(valid ? "routeUnavailable" : "inputTimeout")
                    throw CaptureError.microphoneRoute
                case let .wait(ms):
                    retryNumber += 1
                    mark("retryRequested")
                    try await Task.sleep(for: .milliseconds(ms), tolerance: .milliseconds(15))
                    mark("retryResumed")
                    mark("retryWake" + String(retryNumber))
                case .refresh:
                    // One request to refresh an already activated, empty session.
                    // Never deactivate here or switch to a Bluetooth input.
                    try latch.check()
                    failure = "reactivation"
                    mark("reactivating")
                    #if WAXJOT_ASYNC_ACTIVATION
                    try await requestActivation(plan, refresh: true)
                    #else
                    try session.setActive(true)
                    #endif
                    mark("reactivated")
                    failure = "microphone"
                case .commit:
                    try latch.check()
                    mark("committing")
                    #if WAXJOT_LOCAL_REFRESH
                    #if WAXJOT_RECOVERY_TRIAL
                    recoveringTrial = recovering
                    defer { recoveringTrial = false }
                    #endif
                    trialTimerPlan = plan
                    defer { trialTimerPlan = nil }
                    #endif
                    return prepare()
                }
            }
        } catch {
            guard waitingInput === latch else { return false }
            if Task.isCancelled { mark("inputCancelled"); return false }
            if case CaptureError.interrupted = error { mark("inputInterrupted"); return false }
            let detail = error as NSError
            #if WAXJOT_LOCAL_REFRESH && WAXJOT_EXCLUSIVE_TRIAL
            if failure == "category", !(error is CaptureError) { Self.logTrialError(detail, key: "categoryError") }
            #endif
            let code = detail.domain == NSOSStatusErrorDomain ? detail.code : 0
            UserDefaults.standard.set(["at": Date(), "stage": failure, "code": code],
                                      forKey: "waxjot.standbyFailure")
            mark("inputRejected")
            return false
        }
    }
    #endif

    private var routeChange: NSObjectProtocol?
    private var isPaused = false
    private var signalCheckAt: TimeInterval?
    private var signalSnapshots = [[String: Any]]()
    var onEnd: ((Bool) -> Void)?
    var position: TimeInterval { recorder?.currentTime ?? 0 }
    var writing: Bool { recorder?.isRecording ?? false }

    static func authorize(interactive: Bool) async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .undetermined where interactive:
            return await AVAudioApplication.requestRecordPermission()
        default: return false
        }
    }

    func begin(url: URL, end: Date?, scheduledStart: Date? = nil, shortcutBackup: Bool = false,
               calendarStart: Date? = nil) throws {
        var stage = "preflight"
        do {
            try startSession(url: url, end: end, scheduledStart: scheduledStart,
                             shortcutBackup: shortcutBackup, calendarStart: calendarStart, stage: &stage)
        } catch {
            if scheduledStart != nil || calendarStart != nil {
                let detail = error as NSError
                let code = detail.domain == NSOSStatusErrorDomain ? detail.code : 0
                // Never persist the localized error. It can include the output path.
                UserDefaults.standard.set(["at": Date(), "stage": stage, "code": code],
                                          forKey: "waxjot.standbyFailure")
            }
            throw error
        }
    }

    private func startSession(url: URL, end: Date?, scheduledStart: Date?,
                              shortcutBackup: Bool, calendarStart: Date?, stage: inout String) throws {
        guard recorder == nil else { throw CaptureError.busy }
        guard RecordingBudget.current(at: url.deletingLastPathComponent()).canBegin else {
            throw CaptureError.noStorage
        }
        let session = AVAudioSession.sharedInstance()
        stage = "category"
        #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
        let reuse = scheduledStart != nil && WatchIntentTrial.isExecuting
        if reuse {
            guard let waitingInput, interruption?.latch === waitingInput else { throw CaptureError.interrupted }
            try waitingInput.check()
        } else if waitingInput != nil {
            // An unrelated recording wins. The old task cannot close the new session.
            close()
        }
        #else
        let reuse = false
        #endif
        if retainingInput {
            guard !shortcutBackup, scheduledStart != nil, calendarStart == nil else {
                throw CaptureError.microphoneRoute
            }
            stage = "handoffInput"
            guard let interruption else { throw CaptureError.interrupted }
            try interruption.latch.check()
            #if os(watchOS)
            // A Series 11 can lose its input as the first recorder closes.
            // Ask once to resume the same record-only session, only when
            // there was a built-in input and there is now no route at all.
            // An external input, interruption or refusal ends the handoff.
            guard hadBuiltInInput else { throw CaptureError.microphoneRoute }
            if session.currentRoute.inputs.isEmpty {
                stage = "handoffActivation"
                try interruption.latch.check()
                try session.setActive(true)
                stage = "handoffInput"
            }
            #endif
            guard Self.usingDeviceMicrophone else { throw CaptureError.microphoneRoute }
        } else if !reuse {
            #if os(iOS)
            if shortcutBackup && (scheduledStart != nil || calendarStart != nil) {
                // A background action shouldn't interrupt another app's audio.
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.record, mode: .default)
            }
            #else
            // Compare only the fresh Watch intent. Handoffs retain their input.
            #if WAXJOT_WATCH_MIX && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
            if scheduledStart != nil, WatchIntentTrial.isExecuting {
                #if WAXJOT_EXCLUSIVE_TRIAL
                try session.setCategory(.playAndRecord, mode: .default, options: [])
                UserDefaults.standard.set(Date(), forKey: WatchTrialKeys.prefix + "exclusiveConfigured")
                #else
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
                UserDefaults.standard.set(Date(), forKey: WatchTrialKeys.prefix + "mixConfigured")
                #endif
            } else {
                try session.setCategory(.record, mode: .default)
            }
            #else
            try session.setCategory(.record, mode: .default)
            #endif
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            #endif
            stage = "activation"
            try session.setActive(true)
        }
        #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
        let trial = reuse && scheduledStart == trialTimerPlan?.start ? trialTimerPlan : nil
        // Keep preference writes out of the interval between the hardware
        // clock sample, the recorder call and the final interruption check.
        var timerCall: (invoked: Date, accepted: Bool, returned: Date)?
        var sampledClock: (hardware: TimeInterval, delay: TimeInterval)?
        defer {
            if let trial, let timerCall {
                #if WAXJOT_RECOVERY_TRIAL
                let retry = recoveringTrial
                if !retry && !timerCall.accepted { trialRefusal = .timer }
                #else
                let retry = false
                #endif
                if let sample = sampledClock {
                    if !sample.hardware.isFinite || sample.hardware <= 0 ||
                        !(sample.hardware + sample.delay).isFinite {
                        WatchDelayLab.first("clockInvalid", for: trial, at: timerCall.invoked)
                    } else {
                        // Local diagnostic only. The peer report carries dates, never uptime.
                        UserDefaults.standard.set(sample.hardware, forKey: retry ? WatchTrialKeys.prefix + "recoveryHardwareSeconds" : WatchTrialKeys.prefix + "hardwareSeconds")
                        UserDefaults.standard.set(sample.delay, forKey: retry ? WatchTrialKeys.prefix + "recoveryDelaySeconds" : WatchTrialKeys.prefix + "delaySeconds")
                    }
                }
                WatchDelayLab.first(retry ? "recoveryTimerInvoked" : "timerInvoked", for: trial, at: timerCall.invoked)
                let result = retry ? "recoveryTimerReturned" : "timerReturned"
                WatchDelayLab.first(result + (timerCall.accepted ? "True" : "False"),
                                    for: trial, at: timerCall.returned)
            }
        }
        #endif
        do {
            stage = "microphone"
            // Neither category opts into Bluetooth input.
            #if os(iOS)
            if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(mic)
            }
            #endif
            guard Self.usingDeviceMicrophone else { throw CaptureError.microphoneRoute }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 32000, AVEncoderBitRateKey: 64000,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            stage = "recorderInit"
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            self.recorder = recorder
            #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_EXCLUSIVE_TRIAL && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
            trialEncoder = trial == nil ? nil : recorder
            #endif
            recorder.delegate = self
            // A preset can also start immediately after a failed standby.
            recorder.isMeteringEnabled = end != nil
            stage = "recorderPrepare"
            guard recorder.prepareToRecord() else {
                #if os(watchOS)
                if handoffCanRetry { throw CaptureError.handoffPreparation }
                #endif
                throw CaptureError.session
            }
            stage = "file"
            try Self.protectOutput(at: url)
            if let scheduledStart {
                stage = "deadline"
                guard let end, end > scheduledStart else { throw CaptureError.expired }
                // Activation and preparation can span a suspension. Read
                // the hardware clock before rechecking the wall deadline.
                let clock = recorder.deviceCurrentTime
                let delay = scheduledStart.timeIntervalSinceNow
                // The store validates the selected device and the preparation
                // window against the exact persisted revision before entry.
                guard delay > 0, delay.isFinite, end.timeIntervalSince(scheduledStart).isFinite else {
                    throw CaptureError.expired
                }
                stage = "timer"
                #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
                if reuse {
                    #if WAXJOT_LOCAL_REFRESH
                    guard !Task.isCancelled else {
                        if let trial { WatchDelayLab.first("timerCancelled", for: trial) }
                        throw CaptureError.microphoneRoute
                    }
                    guard Self.usingDeviceMicrophone else {
                        if let trial { WatchDelayLab.first("timerRouteLost", for: trial) }
                        throw CaptureError.microphoneRoute
                    }
                    #else
                    guard !Task.isCancelled, Self.usingDeviceMicrophone else { throw CaptureError.microphoneRoute }
                    #endif
                }
                #endif
                try interruption?.latch.check()
                #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
                if trial != nil { sampledClock = (clock, delay) }
                let invoked = trial == nil ? nil : Date.now
                #endif
                let accepted = recorder.record(atTime: clock + delay, forDuration: end.timeIntervalSince(scheduledStart))
                #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
                if let invoked { timerCall = (invoked, accepted, .now) }
                #endif
                guard accepted else { throw CaptureError.session }
            } else {
                if let calendarStart {
                    // Activation or a clock change may cross the admission
                    // boundary. Never start early or after the grace period.
                    stage = "deadline"
                    guard let end, end > Date(), (0..<30).contains(-calendarStart.timeIntervalSinceNow) else {
                        throw CaptureError.expired
                    }
                    stage = "start"
                }
                try resume(until: end)
            }
            #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
            if reuse { waitingInput = nil }
            #endif
            if end != nil { startSignalCheck() }
            routeChange = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
            ) { [weak self, weak recorder] _ in
                Task { @MainActor in
                    guard let self, let recorder, self.recorder === recorder,
                          !Self.usingDeviceMicrophone else { return }
                    self.onEnd?(false)
                    self.onRouteLoss?()
                }
            }
            if let interruption {
                try interruption.latch.check()
            } else {
                observeInterruptions(session)
            }
        } catch {
            #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
            #if WAXJOT_EXCLUSIVE_TRIAL
            if trial != nil, !(error is CaptureError) {
                Self.logTrialError(error as NSError, key: "captureError")
            }
            #endif
            if let trial, stage == "timer", case CaptureError.interrupted = error {
                WatchDelayLab.first(timerCall == nil ? "timerInterruptedBefore" : "timerInterruptedAfter", for: trial)
            }
            #endif
            close()
            throw error
        }
    }

    var onRouteLoss: (() -> Void)?
    static var usingDeviceMicrophone: Bool {
        let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
        return !inputs.isEmpty && inputs.allSatisfy { $0.portType == .builtInMic }
    }

    /// prepareToRecord creates or replaces the file. Set protection on that
    /// file before the first sample, allowing a locked Stop to reopen it.
    private static func protectOutput(at url: URL) throws {
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        let manager = FileManager.default
        do {
            try manager.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
            #if !targetEnvironment(simulator)
            let actual = try manager.attributesOfItem(atPath: url.path)[.protectionKey]
            guard actual as? FileProtectionType == protection || actual as? String == protection.rawValue
            else { throw CaptureError.fileProtection }
            #endif
        } catch {
            throw CaptureError.fileProtection
        }
    }

    func pause() {
        isPaused = true
        recorder?.pause()
    }

    func resume(until end: Date?) throws {
        guard let recorder else { throw CaptureError.session }
        guard Self.usingDeviceMicrophone else { throw CaptureError.microphoneRoute }
        let result: Bool
        if let end {
            let seconds = end.timeIntervalSinceNow
            guard seconds > 0 else { throw CaptureError.expired }
            result = recorder.record(forDuration: seconds)
        } else {
            result = recorder.record()
        }
        guard result else { throw CaptureError.session }
        isPaused = false
    }

    /// Validate that the input is advancing and bytes actually reached the output file.
    func hasWritten(to url: URL) -> Bool {
        guard position > 0 else { return false }
        let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        return (size?.int64Value ?? 0) > 7
    }

    /// Called by the existing watchdog only after the recorder has written bytes.
    /// A valid AAC stream can contain entirely zeroed samples. Use the meter's
    /// floor, not a speech threshold, so quiet input can still confirm capture.
    func hasSignal() -> Bool {
        guard let next = signalCheckAt else { return true }
        guard let recorder, recorder.isRecording, recorder.isMeteringEnabled else { return false }
        let elapsed = recorder.currentTime
        guard elapsed > 0, elapsed >= next else { return false }
        signalCheckAt = elapsed + (elapsed < 4 ? 0.5 : 2)
        recorder.updateMeters()
        let peak = recorder.peakPower(forChannel: 0)
        let mic = AVAudioApplication.shared
        let valid = peak.isFinite && peak > -160 && peak <= 0 &&
            !mic.isInputMuted && mic.recordPermission == .granted && Self.usingDeviceMicrophone
        if valid || signalSnapshots.count == 1 {
            saveSignalSnapshot(valid ? "signal" : "noSignal", peak: peak)
        }
        guard valid else { return false }
        recorder.isMeteringEnabled = false
        signalCheckAt = nil
        return true
    }

    private func startSignalCheck() {
        signalCheckAt = 0
        signalSnapshots.removeAll(keepingCapacity: true)
        saveSignalSnapshot("armed")
    }

    /// At most three local snapshots for the latest timer. The system mute
    /// flag describes this app's input. Never change it or store route names.
    private func saveSignalSnapshot(_ stage: String, peak: Float? = nil) {
        let mic = AVAudioApplication.shared
        var snapshot: [String: Any] = [
            "at": Date(), "stage": stage, "inputMuted": mic.isInputMuted,
            "permissionGranted": mic.recordPermission == .granted,
            "builtIn": Self.usingDeviceMicrophone
        ]
        if let peak, peak.isFinite { snapshot["peakDBFS"] = peak }
        signalSnapshots.append(snapshot)
        UserDefaults.standard.set(signalSnapshots, forKey: "waxjot.backupSignal")
    }

    func close() {
        #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
        #if WAXJOT_ASYNC_ACTIVATION
        activation.cancel()
        #endif
        waitingInput = nil
        #endif
        if !retainingInput, let interruption {
            NotificationCenter.default.removeObserver(interruption.observer)
            self.interruption = nil
        }
        if let routeChange { NotificationCenter.default.removeObserver(routeChange) }
        routeChange = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        isPaused = false
        signalCheckAt = nil
        signalSnapshots.removeAll()
        if !retainingInput {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    static func usableDuration(_ url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard file.length > 0, rate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw CaptureError.empty
        }
        try file.read(into: buffer)
        guard buffer.frameLength > 0 else { throw CaptureError.empty }
        return Double(file.length) / rate
    }

    // The callback may close A and prepare B synchronously. Holding A
    // through onEnd prolongs its lifetime past closeForHandoff. A nil
    // callback must never match an already-cleared recorder.
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self, weak recorder] in
            guard let self, self.recorder != nil, self.recorder === recorder, !self.isPaused else { return }
            self.onEnd?(flag)
        }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self, weak recorder] in
            guard let self, self.recorder != nil, self.recorder === recorder else { return }
            #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_EXCLUSIVE_TRIAL && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
            if self.trialEncoder === recorder, let error { Self.logTrialError(error as NSError, key: "encodeError") }
            #endif
            self.onEnd?(false)
        }
    }
}
