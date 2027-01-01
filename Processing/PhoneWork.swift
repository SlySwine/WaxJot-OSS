import BackgroundTasks
import UIKit

/// One store for the view and for a headless launch. Background time never
/// marks the screen active or supplies authority to run a microphone.
@MainActor
enum PhoneRuntime {
    static let store = RecorderStore()
    static let identifier = Bundle.main.bundleIdentifier! + ".processing"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-WaxJotPairSite") {
                    task.setTaskCompleted(success: false)
                    return
                }
                #endif
                store.receiveTimeForProcessing(task)
            }
        }
    }
}

/// Preserve the system object's identity so that a late expiration from a
/// completed wake can never cancel a later grant or an active user session.
protocol ProcessingGrant: AnyObject {
    func onExpiration(_ handler: (@Sendable () -> Void)?)
    func setTaskCompleted(success: Bool)
}

extension BGProcessingTask: ProcessingGrant {
    func onExpiration(_ handler: (@Sendable () -> Void)?) { expirationHandler = handler }
}

/// Distinguish a pause before sending from an unknown result after sending.
struct ProcessingPause: Error {}

@MainActor
final class PhoneWork {
    enum Demand: Equatable { case none, receiving, network }
    private var wanted: Demand = .none
    private var submitted: Demand?
    private var updating = false
    private(set) var scheduled: (any ProcessingGrant)?
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private var requestID: UUID?
    private var windowID: UUID?

    var mayFinishRequest: Bool { assertion != .invalid }
    var hasTime: Bool { scheduled != nil }

    // A short assertion protects one in-flight request and its durable
    // checkpoint. It never authorizes starting another request once locked.
    func protectRequest(onExpiration: @escaping @MainActor () -> Void) {
        endRequest()
        guard !hasTime else { return }
        let id = UUID()
        requestID = id
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Save meeting progress") { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.requestID == id else { return }
                self.endRequest()
                onExpiration()
            }
        }
    }

    func endRequest() {
        requestID = nil
        let previous = assertion
        assertion = .invalid
        if previous != .invalid { UIApplication.shared.endBackgroundTask(previous) }
    }

    func begin(_ task: any ProcessingGrant, expired: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard scheduled == nil else {
            task.setTaskCompleted(success: false)
            return false
        }
        submitted = .some(.none)
        wanted = .none
        scheduled = task
        let id = UUID()
        windowID = id
        task.onExpiration { [weak self] in
            Task { @MainActor in
                guard let self, self.windowID == id else { return }
                expired()
                self.complete(success: false)
            }
        }
        return true
    }

    func complete(success: Bool) {
        guard let task = scheduled else { return }
        scheduled = nil
        windowID = nil
        task.onExpiration(nil)
        task.setTaskCompleted(success: success)
    }

    // Collapse simultaneous receipts. Serialize submission with cancellation
    // so that a late OS callback cannot reinstate a removed request.
    func request(_ demand: Demand) {
        wanted = demand
        guard !updating, submitted != wanted else { return }
        updating = true
        Task { @MainActor in
            defer { updating = false }
            while submitted != wanted {
                let next = wanted
                let identifier = PhoneRuntime.identifier
                if next == .none {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                } else {
                    do {
                        try await Self.submit(identifier, network: next == .network)
                    } catch {
                        // OS declined this wake. An ordinary app launch always
                        // resumes from the same durable queue. Never spin here.
                        submitted = nil
                        if next == wanted { return }
                        continue
                    }
                }
                submitted = next
            }
        }
    }

    @concurrent private static func submit(_ identifier: String, network: Bool) async throws {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = false
        request.requiresNetworkConnectivity = network
        if #available(iOS 27, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
            try BGTaskScheduler.shared.submit(request)
        }
    }
}

extension RecorderStore {
    func receiveTimeForProcessing(_ task: any ProcessingGrant) {
        guard phoneWork.begin(task, expired: { [weak self] in
            guard let self, !self.active else { return }
            self.suspendProcessing()
            self.requestAnotherWindow()
        }) else { return }
        retryProtectedStartup()
        expireAudio()
        guard !blocked, !processingAccessUnavailable else {
            phoneWork.complete(success: false)
            return
        }
        if !index.awaitingDeletion.isEmpty { cleanUp() }
        peer.retryPendingDeliveries()
        processNext()
    }

    func eligibleOffscreen(_ id: UUID) -> Bool {
        guard index.canQueueSavedWork(id, watchSession: otherID), let setup = processingSetup,
              let meeting = meetings.first(where: { $0.id == id }) else { return false }
        let chat = ChatGPTAccount.shared
        return setup.mayProcessOffscreen(meeting, activeAccount: chat.canUsePlan ? chat.activeID : nil)
    }

    private func requestAnotherWindow() {
        guard !active, !blocked else { return }
        if backlog.contains(where: eligibleOffscreen) {
            phoneWork.request(.network)
        } else {
            phoneWork.request(peer.isReceiving ? .receiving : .none)
        }
    }

    func updateProcessingTime() {
        if active {
            phoneWork.complete(success: true)
            phoneWork.request(.none)
        } else if phoneWork.hasTime {
            if processing.isEmpty && !peer.isReceiving {
                phoneWork.complete(success: !blocked)
            }
        } else {
            requestAnotherWindow()
        }
    }

    func protectCloudRequest() throws {
        try Task.checkCancellation()
        guard active || phoneWork.hasTime else { throw ProcessingPause() }
        phoneWork.protectRequest { [weak self] in
            guard let self, !self.active, !self.phoneWork.hasTime else { return }
            self.suspendProcessing()
            self.updateProcessingTime()
        }
    }
}

#if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
/// Private hardware check only. Create one ordinary Watch calendar booking
/// using the same save path as the editor. No background task or Watch launch.
@MainActor
enum WatchAlertCheck {
    private static let key = "waxjot.watchAlertCheck49"

    static func startFromTestLaunch() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.count == 3, arguments[1] == "WJReadyCheck49",
              let timestamp = Int(arguments[2]), UserDefaults.standard.object(forKey: key) == nil else { return }
        let start = Date(timeIntervalSince1970: TimeInterval(timestamp))
        Task { @MainActor in
            let store = PhoneRuntime.store
            guard await store.peer.finishPendingScheduleChanges(),
                  (360...540).contains(start.timeIntervalSinceNow),
                  UIApplication.shared.isProtectedDataAvailable, !store.blocked,
                  !store.busy, store.armedPreset == nil, store.currentID == nil, store.otherID == nil,
                  store.pendingStart == nil, !store.processingAccessUnavailable,
                  store.processingSetup?.automatic != true, store.index.pendingStops.isEmpty,
                  !store.presets.contains(where: { !$0.cancelled && $0.end > .now }),
                  UserDefaults.standard.object(forKey: key) == nil else { return }
            let plan = Preset(title: "Watch alert check 49", start: start, end: start.addingTimeInterval(12),
                              microphones: .watch, prepareEarly: true)
            if store.savePreset(plan) { UserDefaults.standard.set(plan.id.uuidString, forKey: key) }
        }
    }
}
#endif

#if WAXJOT_DELAY_LAB
import WatchConnectivity

/// One opt-in, fixed-duration local timing trial. No work on ordinary launches.
/// Under LOCAL_REFRESH the Watch gets the booking immediately, before
/// the standby window. Only the Watch schedules the microphone wake.
@MainActor
enum DelayedWatchTrial {
    static let taskID = Bundle.main.bundleIdentifier! + ".watchtiming"
    #if WAXJOT_WATCH_INTENT
    static let meeting = WatchIntentWindow.meeting
    #else
    static let meeting = WatchIntentWindow.legacyPhoneTrial
    #endif
    static let defaults = UserDefaults.standard
    static let prefix = WatchTrialKeys.prefix
    static var launched = false
    static var flight: Task<Void, Never>?
    static var grant: BGTask?

    static func mark(_ key: String) {
        defaults.set(Date(), forKey: prefix + key)
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            MainActor.assumeIsolated {
                guard task is BGAppRefreshTask, grant == nil else {
                    task.setTaskCompleted(success: false)
                    return
                }
                #if WAXJOT_LOCAL_REFRESH
                // An unexpired task from a prior version cannot release this trial.
                task.setTaskCompleted(success: true)
                return
                #else
                mark("wake")
                grant = task
                task.expirationHandler = {
                    Task { @MainActor in
                        mark("expired")
                        flight?.cancel()
                        finish(false)
                    }
                }
                flight = Task { @MainActor in
                    let result = await release()
                    if !Task.isCancelled { finish(result) }
                }
                #endif
            }
        }
    }

    private static func finish(_ success: Bool) {
        guard let grant else { return }
        grant.expirationHandler = nil
        Self.grant = nil
        flight = nil
        mark(success ? "sent" : "withheld")
        grant.setTaskCompleted(success: success)
    }

    private static func release() async -> Bool {
        let store = PhoneRuntime.store
        defaults.set(store.active, forKey: prefix + "phoneActiveAtWake")
        guard await store.peer.finishPendingScheduleChanges(), !Task.isCancelled,
              !store.blocked, store.processingSetup?.automatic != true,
              store.currentID == nil, store.otherID == nil, store.armedPreset == nil,
              !store.suppressedStarts.contains(meeting),
              !store.index.pendingStops.contains(meeting),
              let plan = store.presets.first(where: { $0.id == meeting }),
              let original = defaults.object(forKey: prefix + "revision") as? Date,
              let start = defaults.object(forKey: prefix + "target") as? Date,
              plan.revision == original, plan.start == start, plan.end == start.addingTimeInterval(12),
              plan.usesFiveMinuteWatchStandby, plan.watchMayPrepare(at: .now, in: store.index),
              defaults.object(forKey: prefix + "released") == nil else { return false }
        #if WAXJOT_WATCH_INTENT
        guard !store.busy, store.pendingStart == nil, !store.processingAccessUnavailable,
              WatchIntentWindow.permits(plan, in: store.index, at: .now),
              WatchIntentActivity.current(plan) else { mark("activityMissing"); return false }
        mark("activityAtDispatch")
        #endif
        mark("released")
        return store.peer.send(.preset(plan))
    }

    static func startFromTestLaunch() {
        let args = ProcessInfo.processInfo.arguments
        guard !launched else { return }
        launched = true
        if args.contains("WJLatencyControl") {
            Task { @MainActor in
                let store = PhoneRuntime.store
                guard await store.peer.finishPendingScheduleChanges(),
                      WCSession.isSupported(), WCSession.default.activationState == .activated,
                      WCSession.default.isPaired, WCSession.default.isWatchAppInstalled,
                      !store.presets.contains(where: { $0.id == meeting && $0.end > .now && !$0.cancelled }) else {
                    mark("controlBlocked")
                    return
                }
                let sent = Date()
                WCSession.default.transferUserInfo([prefix + "controlSent":sent])
                defaults.set(sent, forKey: prefix + "controlSent")
            }
            return
        }
        #if WAXJOT_WATCH_INTENT
        if args.contains("WJIntentFinish") {
            Task { @MainActor in
                guard let target = defaults.object(forKey: prefix + "target") as? Date,
                      Date.now.timeIntervalSince(target) >= 12 else { return }
                await WatchIntentActivity.end()
                mark("ended")
            }
            return
        }
        let launch = "WJIntentPhone"
        let title = "WaxJot Watch intent test"
        #else
        let launch = "WJDelayedPhone"
        let title = "WaxJot five-minute test"
        #endif
        guard let i = args.firstIndex(of: launch),
              args.indices.contains(i+1), let seconds = Int(args[i+1]) else { return }
        let start = Date(timeIntervalSince1970: TimeInterval(seconds))
        Task { @MainActor in
            let store = PhoneRuntime.store
            #if !WAXJOT_LOCAL_REFRESH
            guard UIApplication.shared.backgroundRefreshStatus == .available else { mark("setupBlocked"); return }
            #endif
            #if WAXJOT_FOREGROUND_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
            let testWindow: ClosedRange<TimeInterval> = 305...370
            #elseif WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
            let testWindow: ClosedRange<TimeInterval> = 420...960
            #else
            let testWindow: ClosedRange<TimeInterval> = 1080...3300
            #endif
            guard testWindow.contains(start.timeIntervalSinceNow),
                  UIApplication.shared.isProtectedDataAvailable,
                  !store.blocked, !store.busy, store.armedPreset == nil, store.currentID == nil,
                  store.otherID == nil, store.pendingStart == nil, !store.processingAccessUnavailable,
                  store.processingSetup?.automatic != true,
                  defaults.object(forKey: prefix + "released") == nil,
                  !store.presets.contains(where: { $0.id == meeting || (!$0.cancelled && $0.end > .now && $0.start < start.addingTimeInterval(12)) })
            else { mark("setupBlocked"); return }
            let plan = Preset(id: meeting, title: title, start: start,
                              end: start.addingTimeInterval(12), microphones: .watch,
                              prepareEarly: true, fiveMinuteWatchStandby: true)
            guard store.savePreset(plan),
                  let saved = store.presets.first(where: { $0.id == meeting }) else {
                mark("saveFailed")
                return
            }
            #if WAXJOT_WATCH_INTENT
            guard await WatchIntentActivity.begin(saved),
                  store.presets.contains(where: { $0.id == meeting && $0.revision == saved.revision && !$0.cancelled }),
                  store.processingSetup?.automatic != true else {
                mark("activityBlocked")
                await WatchIntentActivity.end()
                if store.presets.contains(where: { $0.id == meeting && $0.revision == saved.revision && !$0.cancelled }) {
                    store.cancel(saved)
                }
                return
            }
            mark("activityStarted")
            #endif
            defaults.set(saved.revision, forKey: prefix + "revision")
            defaults.set(start, forKey: prefix + "target")
            defaults.set(saved.watchStandbyStart, forKey: prefix + "due")
            #if WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
            // savePreset's first send was held until the Live Activity and the
            // exact saved revision were known. Release it now, without relying
            // on an iPhone refresh or re-sending during the five-minute window.
            guard !Task.isCancelled, !store.blocked, !store.busy, !store.processingAccessUnavailable,
                  store.currentID == nil, store.otherID == nil, store.armedPreset == nil,
                  store.pendingStart == nil, !store.suppressedStarts.contains(meeting),
                  !store.index.pendingStops.contains(meeting),
                  WatchIntentActivity.current(saved), Date.now < saved.watchStandbyStart else {
                mark("activityBlocked")
                await WatchIntentActivity.end()
                if store.presets.contains(where: { $0.id == meeting && $0.revision == saved.revision && !$0.cancelled }) {
                    store.cancel(saved)
                }
                return
            }
            mark("activityAtDispatch")
            mark("released")
            if store.peer.send(.preset(saved)) {
                mark("sent")
            } else {
                mark("submitFailed")
                defaults.removeObject(forKey: prefix + "released")
                store.cancel(saved)
                await WatchIntentActivity.end()
            }
            #else
            do {
                try await submit(at: saved.watchStandbyStart)
                mark("submitted")
            } catch {
                #if WAXJOT_WATCH_INTENT
                await WatchIntentActivity.end()
                #endif
                mark("submitFailed")
                store.cancel(saved)
            }
            #endif
        }
    }

    @concurrent private static func submit(at date: Date) async throws {
        let request = BGAppRefreshTaskRequest(identifier: await taskID)
        request.earliestBeginDate = date
        if #available(iOS 27, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
            try BGTaskScheduler.shared.submit(request)
        }
    }
}
#endif
