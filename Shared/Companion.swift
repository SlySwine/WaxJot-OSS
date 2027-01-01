import CryptoKit
import Foundation
import os
import WatchConnectivity

#if WAXJOT_DELAY_LAB
// Private device trial. Keep only timing and scene state, never the payload.
enum WatchDelayLab {
    private static let lock = OSAllocatedUnfairLock()

    #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
    static func observe(_ event: WatchIntentWindow.Lifecycle, at now: Date = .now) {
        lock.withLock {
            let defaults = UserDefaults.standard
            let key = WatchTrialKeys.prefix + event.rawValue
            guard event.shouldMark(target: defaults.object(forKey: WatchTrialKeys.prefix + "refreshTarget") as? Date,
                                   previous: defaults.object(forKey: key) as? Date, at: now) else { return }
            defaults.set(now, forKey: key)
        }
    }
    #endif

    #if os(iOS)
    static func mayQueue(_ plan: Preset, at now: Date) -> Bool {
        let defaults = UserDefaults.standard
        guard plan.usesFiveMinuteWatchStandby, !plan.cancelled,
              let target = defaults.object(forKey: WatchTrialKeys.prefix + "target") as? Date, target == plan.start,
              let revision = defaults.object(forKey: WatchTrialKeys.prefix + "revision") as? Date, revision == plan.revision,
              let released = defaults.object(forKey: WatchTrialKeys.prefix + "released") as? Date else { return false }
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
        // The only transport opportunity in this comparison is before the wake window.
        return WatchIntentWindow.maySend(plan, target: target, revision: revision,
                                         released: released, at: now)
        #else
        guard released.timeIntervalSince(plan.revision) >= 0,
              released.timeIntervalSince(plan.start) >= -300,
              now.timeIntervalSince(released) >= 0, now < plan.start else { return false }
        return true
        #endif
    }
    #endif

    @discardableResult
    static func first(_ stage: String, for plan: Preset, at now: Date = .now,
                      preparingForeground: Bool? = nil) -> Bool {
        #if WAXJOT_WATCH_INTENT
        guard plan.id == WatchIntentWindow.meeting else { return false }
        #endif
        guard plan.usesFiveMinuteWatchStandby, !plan.cancelled else { return false }
        let key = WatchTrialKeys.prefix + stage
        return lock.withLock {
            let defaults = UserDefaults.standard
            if let prior = defaults.object(forKey: key) as? Date,
               prior.timeIntervalSince(plan.revision) >= 0 { return false }
            if let preparingForeground {
                defaults.set(preparingForeground, forKey: WatchTrialKeys.prefix + "preparingForeground")
            }
            defaults.set(now, forKey: key)
            return true
        }
    }
}
#endif

/// A live optimization only. Older peers ignore this message and still
/// receive the usual verified file. A probe is never an acknowledgement.
private struct ReceiptProbe: Codable, Sendable {
    let meeting: UUID
    let track: UUID
}

/// A small manifest travels with each finalized track. Never encode the whole meeting.
private struct TrackManifest: Codable, Sendable {
    let id: UUID
    let title: String
    let started: Date
    let language: String
    let track: RecordingTrack
    let bytes: Int64
    let digest: Data
    var interrupted: Bool? = nil

    var meeting: Meeting {
        Meeting(id: id, title: title, started: started, language: language, interrupted: interrupted)
    }

    static func measure(_ url: URL) throws -> (bytes: Int64, digest: Data) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try autoreleasepool(invoking: { try handle.read(upToCount: 256 * 1024) }),
              !data.isEmpty {
            try Task.checkCancellation()
            count += Int64(data.count)
            hash.update(data: data)
        }
        guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return (count, Data(hash.finalize()))
    }

    func verify(_ url: URL) throws {
        let name = track.fileName
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.contains("\0"), track.duration.isFinite, track.duration >= 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let actual = try Self.measure(url)
        guard bytes == actual.bytes, digest == actual.digest else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}

/// Serialize file readers. A receipt or transcription can cancel the work
/// between reads so an open file descriptor won't retain hours of audio.
private actor AudioTransferWorker {
    #if os(watchOS)
    func verifyRepair(_ track: RecordingTrack, at url: URL) throws {
        guard let original = track.originalID else { return }
        let library = RecordingLibrary(folder: url.deletingLastPathComponent())
        let source = library.folder.appendingPathComponent("\(original).aac")
        guard try library.byteCountIfPresent(at: source) != nil else { return }
        try IncomingAudio.verifyRepair(url, from: source)
    }
    #endif

    func metadata(_ track: RecordingTrack, id: UUID, title: String, start: Date,
                  language: String, url: URL) throws -> Data {
        try Task.checkCancellation()
        #if os(watchOS)
        try verifyRepair(track, at: url)
        #endif
        let measured = try TrackManifest.measure(url)
        var shared = track
        shared.originalID = nil
        let manifest = TrackManifest(id: id, title: title, started: start, language: language,
                                     track: shared, bytes: measured.bytes, digest: measured.digest,
                                     interrupted: track.originalID == nil ? nil : true)
        return try JSONEncoder().encode(manifest)
    }

    func verify(_ url: URL, manifest: TrackManifest) throws -> IncomingAudio {
        try Task.checkCancellation()
        guard manifest.track.mic == .watch else { throw AudioIntegrity.Failure.unreadable }
        let incoming = try IncomingAudio.prepareInbox(url, to: RecordingLibrary().url(manifest.track),
                                                      duration: manifest.track.duration, verify: manifest.verify)
        try Task.checkCancellation()
        try AudioRecovery.verify(url, against: incoming.report)
        return incoming
    }
}

@MainActor
final class Companion: NSObject, WCSessionDelegate {
    var onEvent: ((PeerEvent) -> Void)?
    /// A false result leaves an idempotent event in the inbox for next launch.
    var eventCommitted: ((PeerEvent) -> Bool)?
    #if os(watchOS)
    /// Live connectivity is a chance to recheck local standby. Replaying a
    /// staged message during a cold launch is not a connectivity wake.
    var onStandbyOpportunity: ((Preset?) -> Void)?
    /// Older repairs may contain only the audio before a damaged packet.
    var repairForReceipt: ((UUID) -> (meeting: UUID, track: RecordingTrack, url: URL)?)?
    private var checkingReceipts: [UUID: (id: UUID, task: Task<Void, Never>, staged: Set<URL>)] = [:]
    #endif
    var onFile: ((Meeting, RecordingTrack, IncomingAudio) -> Void)?
    /// Remains true through installation and acknowledgement so cleanup
    /// cannot release a background task between verifying and saving a file.
    var isReceiving: Bool { !receiving.isEmpty }
    var receivingMeetingIDs: Set<UUID> { Set(receiving.values.map(\.id)) }
    var onReceivingChanged: ((Bool) -> Void)?
    /// A late delivery for a retired meeting only needs the two IDs to let
    /// the store repeat its receipt or deletion notice.
    var onDiscardedFile: ((UUID, UUID) -> Void)?
    var onReady: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onPreferences: ((WaxAccent, Bool) -> Void)?

    private var preparing: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var receiving: [URL: (id: UUID, track: UUID, task: Task<Void, Never>)] = [:]
    private struct PendingRemoval {
        let meeting: UUID?
        let audio: Bool
    }
    private var failedRemovals: [URL: PendingRemoval] = [:]
    private let io = AudioTransferWorker()
    private nonisolated let retired = OSAllocatedUnfairLock(initialState: Set<UUID>())
    private var recoveredInbox = false
    private nonisolated let callbacks = DispatchGroup()
    // A named Watch refresh must drain incoming changes before it can
    // prepare. Only a connectivity wake also waits for older Watch audio.
    #if os(watchOS)
    private let watchAudio = DispatchGroup()
    #else
    private var watchAudio: DispatchGroup { callbacks }
    #endif
    private nonisolated static let eventKey = "waxjot.event.v1"
    private nonisolated static let fileKey = "waxjot.track.v1"
    private nonisolated static let probeKey = "waxjot.receipt-probe.v1"
    private nonisolated static let dualKey = "waxjot.dual"

    private var session: WCSession? {
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        guard session.activationState == .activated else { return nil }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { return nil }
        #else
        guard session.isCompanionAppInstalled else { return nil }
        #endif
        return session
    }

    #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && os(watchOS) && !targetEnvironment(simulator)
    func sendTrialFailure(for plan: Preset) {
        typealias Receipt = WatchIntentWindow.FailureReceipt
        guard let session, let data = Receipt.snapshot(plan, at: .now, event: {
            UserDefaults.standard.object(forKey: Receipt.prefix + $0) as? Date
        }) else { return }
        session.transferUserInfo([Receipt.wireKey: data])
    }
    #endif

    func activate() {
        if !recoveredInbox {
            // No WCSession delegate may be moving a new file during this scan.
            recoveredInbox = true
            recoverInbox()
        }
        recoverEvents()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Foreground retry without resetting WCSession or racing a delegate
    /// that is still writing a file and its manifest. Replayed events are
    /// idempotent. Live recording commands never enter the retry inbox.
    func retryPendingDeliveries() {
        for url in failedRemovals.keys { removeTemporary(url) }
        recoverEvents()
        guard let session else { return }
        recoverEvents(outbound: session)
        expediteReceipts(in: session)
    }

    // WCSession serializes delegate calls off the main thread. Keep FIFO order
    // across the dispatch to the store, including Stop arriving after Start.
    private nonisolated func submit(_ action: @escaping @MainActor @Sendable (Companion) -> Void) {
        callbacks.enter()
        DispatchQueue.main.async { [self] in
            defer { callbacks.leave() }
            action(self)
        }
    }

    private var callbacksFinished: Bool {
        callbacks.wait(timeout: .now()) == .success
    }

    #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_RECOVERY_TRIAL && WAXJOT_DELAY_LAB
    var trialDeliveryHold: WatchIntentWindow.Hold? {
        guard callbacksFinished else { return .gateCallbacks }
        guard WCSession.isSupported() else { return nil }
        let session = WCSession.default
        guard session.delegate === self else { return .gateDelegate }
        guard session.activationState == .activated else { return .gateActivating }
        return session.hasContentPending ? .gateContent : nil
    }
    #endif

    var canPrepareAfterDelivery: Bool {
        #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_RECOVERY_TRIAL && WAXJOT_DELAY_LAB
        return trialDeliveryHold == nil
        #else
        guard callbacksFinished else { return false }
        guard WCSession.isSupported() else { return true }
        let session = WCSession.default
        // Reachability isn't required. A disconnected device can follow its
        // local schedule once activation and queued cancellations settle.
        return session.delegate === self && session.activationState == .activated && !session.hasContentPending
        #endif
    }

    func finishPendingScheduleChanges(tracing trial: Preset? = nil) async -> Bool {
        if canPrepareAfterDelivery {
            Self.traceWait("waitFast", for: trial)
            return true
        }
        return await waitForDelivery(includingWatchAudio: false, tracing: trial)
    }

    @discardableResult
    func handleBackgroundDelivery() async -> Bool {
        await waitForDelivery(includingWatchAudio: true)
    }

    #if os(watchOS)
    /// Finishing a recording can start asynchronous metadata work after
    /// incoming changes drained. Only wait if a transfer is being prepared.
    /// An unacknowledged file alone must never prolong a background wake.
    func finishPreparingWatchTransfers() async {
        guard !Task.isCancelled, !preparing.isEmpty else { return }
        await handleBackgroundDelivery()
    }
    #endif

    // A reconnect can drain independently. Only the scheduled caller supplies
    // a trace token, including to observers invoked outside the main actor.
    private nonisolated static func traceWait(_ stage: String, for trial: Preset?) {
        #if os(watchOS) && WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        if let trial { WatchDelayLab.first(stage, for: trial) }
        #endif
    }

    /// Both paths share one deadline for activation, pending content and
    /// the relevant callbacks. Recheck them together after every wake.
    private func waitForDelivery(includingWatchAudio: Bool, tracing trial: Preset? = nil) async -> Bool {
        Self.traceWait("waitEntered", for: trial)
        guard WCSession.isSupported() else {
            Self.traceWait("waitUnsupported", for: trial)
            return false
        }
        let session = WCSession.default
        guard session.delegate === self else {
            Self.traceWait("waitNoDelegate", for: trial)
            return false
        }
        func pendingGroup() -> DispatchGroup? {
            if !callbacksFinished { return callbacks }
            #if os(watchOS)
            if includingWatchAudio, watchAudio.wait(timeout: .now()) != .success { return watchAudio }
            #endif
            return nil
        }
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let activation = session.observe(\.activationState, options: [.new]) { _, _ in
            Self.traceWait("waitObservedActivation", for: trial)
            signal.yield()
        }
        let pending = session.observe(\.hasContentPending, options: [.new]) { _, _ in
            Self.traceWait("waitObservedContent", for: trial)
            signal.yield()
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            guard !Task.isCancelled else { return }
            Self.traceWait("waitTimeout", for: trial)
            signal.finish()
        }
        defer {
            activation.invalidate()
            pending.invalidate()
            timeout.cancel()
            signal.finish()
        }
        Self.traceWait("waitListening", for: trial)
        signal.yield()
        for await _ in events {
            Self.traceWait("waitReceivedEvent", for: trial)
            guard !Task.isCancelled else {
                Self.traceWait("waitCancelled", for: trial)
                return false
            }
            guard session.activationState == .activated else {
                Self.traceWait("waitNeedsActivation", for: trial)
                continue
            }
            guard !session.hasContentPending else {
                Self.traceWait("waitHasContent", for: trial)
                continue
            }
            // A delegate may have finished dispatching before its main-actor
            // handler, protected file verification, or transfer preparation ends.
            if let pending = pendingGroup() {
                Self.traceWait("waitRegisteredGroup", for: trial)
                pending.notify(queue: .main) {
                    Self.traceWait("waitGroupNotified", for: trial)
                    signal.yield()
                }
                continue
            }
            Self.traceWait("waitBeforeYield", for: trial)
            await Task.yield()
            Self.traceWait("waitAfterYield", for: trial)
            if pendingGroup() == nil && session.activationState == .activated && !session.hasContentPending {
                Self.traceWait(Task.isCancelled ? "waitCancelled" : "waitSettled", for: trial)
                return !Task.isCancelled
            }
            Self.traceWait("waitRecheck", for: trial)
            signal.yield()
        }
        Self.traceWait(Task.isCancelled ? "waitCancelled" : "waitStreamEnded", for: trial)
        return false
    }
    #if os(iOS)
    /// Only the latest preferences matter after a long disconnection.
    func syncPreferences(_ accent: WaxAccent, dual: Bool) {
        guard let session else { return }
        var context = session.applicationContext
        guard context[WaxAccent.preferenceKey] as? Int != accent.rgb ||
              context[Self.dualKey] as? Bool != dual else { return }
        context[WaxAccent.preferenceKey] = accent.rgb
        context[Self.dualKey] = dual
        // A failure is retried on the next activation or reachability change.
        try? session.updateApplicationContext(context)
    }
    #else
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let rgb = applicationContext[WaxAccent.preferenceKey] as? Int else { return }
        let dual = applicationContext[Self.dualKey] as? Bool ?? false
        submit { $0.onPreferences?(WaxAccent(saved: rgb), dual) }
    }
    #endif

    /// Success means dispatch or enqueue, never proof that a second mic started.
    @discardableResult
    func send(_ event: PeerEvent, live: Bool = false) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard WCSession.isSupported(), let encoded = try? encoder.encode(event) else { return false }
        #if WAXJOT_DELAY_LAB && os(iOS)
        if case .preset(let plan) = event, plan.fiveMinuteWatchStandby == true, !plan.cancelled {
            // Live reachability callbacks must pass the same release gate.
            guard WatchDelayLab.mayQueue(plan, at: .now) else { return false }
            guard let session else { return retainForRetry(encoded) }
            enqueue(encoded, in: session)
            return true
        }
        #endif
        if live || !event.replayable {
            guard let session, session.isReachable else { return false }
            session.sendMessage([Self.eventKey: encoded], replyHandler: nil) { [weak self] _ in
                Task { @MainActor in self?.onFailure?("The other device didn’t confirm the request.") }
            }
            return true
        }
        if let session {
            enqueue(encoded, in: session)
            // A reachable peer should not miss its foreground preparation
            // window or a cancellation while the durable copy is in transit.
            if session.isReachable {
                switch event {
                case .receipt, .preset, .accepted:
                    session.sendMessage([Self.eventKey: encoded], replyHandler: nil, errorHandler: nil)
                default: break
                }
            }
            return true
        }
        // A stop or receipt may be generated while WCSession is still activating.
        return retainForRetry(encoded)
    }

    private func enqueue(_ data: Data, in session: WCSession) {
        guard !session.outstandingUserInfoTransfers.contains(where: {
            $0.userInfo[Self.eventKey] as? Data == data
        }) else { return }
        #if WAXJOT_DELAY_LAB && os(iOS)
        // Recovery also enqueues directly, including after a cold launch.
        var trial: Preset?
        if case .preset(let plan)? = try? JSONDecoder().decode(PeerEvent.self, from: data),
           plan.fiveMinuteWatchStandby == true, !plan.cancelled {
            guard WatchDelayLab.mayQueue(plan, at: .now) else { return }
            trial = plan
        }
        #endif
        session.transferUserInfo([Self.eventKey: data])
        #if WAXJOT_DELAY_LAB && os(iOS)
        if let trial {
            WatchDelayLab.first("queued", for: trial)
            #if WAXJOT_LOCAL_REFRESH
            if session.activationState == .activated {
                UserDefaults.standard.set(session.isComplicationEnabled,
                                          forKey: WatchTrialKeys.prefix + "faceEnabled")
            }
            #endif
        }
        #endif
    }

    /// A durable receipt may have been queued while the Watch was offline.
    /// On reconnect, offer the same ID immediately without canceling its retry.
    private func expediteReceipts(in session: WCSession) {
        guard session.isReachable else { return }
        for transfer in session.outstandingUserInfoTransfers {
            guard let data = transfer.userInfo[Self.eventKey] as? Data,
                  case .receipt? = try? JSONDecoder().decode(PeerEvent.self, from: data) else { continue }
            session.sendMessage([Self.eventKey: data], replyHandler: nil, errorHandler: nil)
        }
    }

    private nonisolated static func stage(_ data: Data, incoming: PeerEvent? = nil) throws -> URL {
        let name: String
        switch incoming {
        case .receipt(let track)?:
            // A receipt contains only this track ID. Live delivery, durable
            // delivery and later probes must leave just one retry on disk.
            name = "in-receipt-" + track.uuidString
        case .some:
            name = "in-" + UUID().uuidString
        case nil:
            name = "out-" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let url = try inbox().appendingPathComponent(name).appendingPathExtension("event")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    @discardableResult private func retainForRetry(_ data: Data) -> Bool {
        do {
            _ = try Self.stage(data)
            return true
        } catch {
            onFailure?("Couldn’t save a pending update. Check both devices.")
            return false
        }
    }

    private func recoverEvents(outbound: WCSession? = nil) {
        let prefix = outbound == nil ? "in-" : "out-"
        guard let folder = try? Self.inbox(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder,
                  includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "event" && file.lastPathComponent.hasPrefix(prefix) {
            guard let data = try? Data(contentsOf: file),
                  let event = try? JSONDecoder().decode(PeerEvent.self, from: data),
                  event.replayable else { continue }
            if let outbound {
                // Even an expired revision can revoke an older future start.
                // The receiving store retires it without arming a recorder.
                enqueue(data, in: outbound)
                // WCSession owns the persistent queue after transferUserInfo.
                try? FileManager.default.removeItem(at: file)
            } else if case .receipt = event, !file.lastPathComponent.hasPrefix("in-receipt-"),
                      let retry = try? Self.stage(data, incoming: event) {
                // Migrate earlier per-delivery receipts only after their
                // replacement is durable. A failed write keeps the old path.
                try? FileManager.default.removeItem(at: file)
                apply(event, staged: retry)
            } else {
                apply(event, staged: file)
            }
        }
    }

    private func apply(_ event: PeerEvent, staged: URL?) {
        guard let onEvent else { return }
        #if os(watchOS)
        if case .receipt(let track) = event, let repair = repairForReceipt?(track) {
            // Coalesce live and durable copies. Keep the staged receipt for
            // replay if validation or the subsequent index write fails.
            if checkingReceipts[track] != nil {
                if let staged { checkingReceipts[track]?.staged.insert(staged) }
                return
            }
            watchAudio.enter()
            let task = Task(priority: .utility) {
                defer { watchAudio.leave() }
                let safe = (try? await io.verifyRepair(repair.track, at: repair.url)) != nil
                guard let check = checkingReceipts.removeValue(forKey: track) else { return }
                if !Task.isCancelled, !isRetired(repair.meeting) {
                    guard safe else {
                        onFailure?("The iPhone copy may be incomplete. The original is still here. Only discard the Watch copy if you no longer need it.")
                        return
                    }
                    onEvent(event)
                }
                if eventCommitted?(event) != false {
                    for url in check.staged { try? FileManager.default.removeItem(at: url) }
                }
            }
            checkingReceipts[track] = (repair.meeting, task, Set([staged].compactMap { $0 }))
            return
        }
        #endif
        onEvent(event)
        if let staged, eventCommitted?(event) != false {
            try? FileManager.default.removeItem(at: staged)
        }
    }

    private func queued(_ id: UUID, in session: WCSession) -> Bool {
        session.outstandingFileTransfers.contains { item in
            guard let data = item.file.metadata?[Self.fileKey] as? Data else { return false }
            return (try? JSONDecoder().decode(TrackManifest.self, from: data))?.track.id == id
        }
    }

    func purgeAudio(for meetingID: UUID) { purgeAudio(for: [meetingID]) }

    /// Call only after the store has durably retired these meetings. This
    /// never deletes a recording from the library. The store owns originals.
    func purgeAudio(for ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        retired.withLock { $0.formUnion(ids) }
        #if os(watchOS)
        for check in checkingReceipts.values where ids.contains(check.id) { check.task.cancel() }
        #endif
        for (_, item) in preparing where ids.contains(item.id) { item.task.cancel() }
        for (url, item) in receiving where ids.contains(item.id) {
            item.task.cancel()
            removeTemporary(url, meeting: item.id)
            endDelivery(url)
            onDiscardedFile?(item.id, item.track)
        }
        cancelRetiredTransfers()
    }

    private nonisolated func isRetired(_ id: UUID) -> Bool {
        retired.withLock { $0.contains(id) }
    }

    private func cancelRetiredTransfers() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        for item in WCSession.default.outstandingFileTransfers {
            guard let data = item.file.metadata?[Self.fileKey] as? Data,
                  let manifest = try? JSONDecoder().decode(TrackManifest.self, from: data),
                  isRetired(manifest.id) else { continue }
            item.cancel()
        }
    }

    func transfer(_ track: RecordingTrack, meeting: Meeting, url: URL) {
        let id = meeting.id
        guard track.mic == .watch, !isRetired(id), let session,
              preparing[track.id] == nil else { return }
        // The phone may already have saved the transcript from its own
        // microphone. Give its durable receipt a short head start even when
        // an earlier payload is queued. Silence is never permission to delete.
        let probe = ReceiptProbe(meeting: id, track: track.id)
        let reachable = session.isReachable
        if reachable, let data = try? JSONEncoder().encode(probe) {
            session.sendMessage([Self.probeKey: data], replyHandler: nil, errorHandler: nil)
        }
        guard !queued(track.id, in: session) else { return }
        watchAudio.enter()
        let task = Task(priority: .utility) { [title = meeting.title, start = meeting.started, language = meeting.language] in
            defer {
                preparing[track.id] = nil
                watchAudio.leave()
            }
            do {
                if reachable { try await Task.sleep(for: .milliseconds(500)) }
                try Task.checkCancellation()
                let data = try await io.metadata(track, id: id, title: title, start: start, language: language, url: url)
                guard !Task.isCancelled, !isRetired(id), let current = self.session,
                      !queued(track.id, in: current), FileManager.default.fileExists(atPath: url.path) else { return }
                current.transferFile(url, metadata: [Self.fileKey: data])
            } catch {
                guard !Task.isCancelled, !isRetired(id) else { return }
                onFailure?(track.originalID == nil
                    ? "Couldn’t read the audio for transfer. Try again."
                    : "Couldn’t verify the repaired copy. The original is still saved on your Watch.")
            }
        }
        preparing[track.id] = (id, task)
    }

    // WCSession removes its temporary file as soon as the delegate returns.
    // Persist a protected copy and its manifest before dispatching validation.
    private nonisolated static func inbox() throws -> URL {
        let fm = FileManager.default
        var folder = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                appropriateFor: nil, create: true)
            .appendingPathComponent("WaxJotInbox", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        callbacks.enter()
        defer { callbacks.leave() }
        do {
            guard let data = file.metadata?[Self.fileKey] as? Data else { throw CocoaError(.fileReadCorruptFile) }
            let manifest = try JSONDecoder().decode(TrackManifest.self, from: data)
            if isRetired(manifest.id) {
                // Leave the WCSession file in place for the system to remove
                // on return. No app-owned copy is made.
                if manifest.track.mic == .watch {
                    let id = manifest.id, track = manifest.track.id
                    submit { $0.onDiscardedFile?(id, track) }
                }
                return
            }
            let url = try Self.inbox().appendingPathComponent(UUID().uuidString)
            let fm = FileManager.default
            try fm.moveItem(at: file.fileURL, to: url)
            do {
                try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                     ofItemAtPath: url.path)
                try data.write(to: url.appendingPathExtension("json"),
                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } catch {
                do { try Self.unlinkTemporary(url) }
                catch { submit { $0.removeTemporary(url, meeting: manifest.id) } }
                throw error
            }
            submit { $0.deliver(url, manifest: manifest) }
        } catch {
            submit { $0.onFailure?("Couldn’t receive the recording. Retry from the other device.") }
        }
    }

    /// Check only known failed handoffs, never another recording or the
    /// system's temporary files. The library owns the original after install.
    func hasPendingInboxAudio(for id: UUID) -> Bool {
        failedRemovals.values.contains { $0.meeting == id && $0.audio }
    }

    func finishInboxCleanup(for id: UUID) -> Bool {
        for (url, item) in failedRemovals where item.meeting == id {
            removeTemporary(url, meeting: id)
        }
        return !hasPendingInboxAudio(for: id)
    }

    private nonisolated static func unlinkTemporary(_ url: URL) throws {
        let fm = FileManager.default
        do {
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
            else { throw CocoaError(.fileWriteNoPermission) }
            try fm.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // Already moved into the library or removed by an earlier purge.
        }
    }

    /// Remove audio first. A failed audio unlink must leave the manifest in
    /// place so a relaunch can still link the pending cleanup to its meeting.
    private func removeTemporary(_ url: URL, meeting: UUID? = nil) {
        var audio = true
        do {
            try Self.unlinkTemporary(url)
            audio = false
            try Self.unlinkTemporary(url.appendingPathExtension("json"))
            failedRemovals.removeValue(forKey: url)
        } catch {
            let previous = failedRemovals[url]
            failedRemovals[url] = PendingRemoval(meeting: meeting ?? previous?.meeting, audio: audio)
            if previous == nil { onFailure?("Couldn’t remove a temporary transfer. Reopen WaxJot to retry.") }
        }
    }

    private func recoverInbox() {
        guard let folder = try? Self.inbox(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder,
                  includingPropertiesForKeys: nil) else { return }
        let existing = Set(files.map(\.lastPathComponent))
        for file in files {
            if file.pathExtension.isEmpty, UUID(uuidString: file.lastPathComponent) != nil {
                if !existing.contains(file.lastPathComponent + ".json") { removeTemporary(file) }
                continue
            }
            guard file.pathExtension == "json" else { continue }
            let url = file.deletingPathExtension()
            guard UUID(uuidString: url.lastPathComponent) != nil else { continue }
            guard let data = try? Data(contentsOf: file),
                  let manifest = try? JSONDecoder().decode(TrackManifest.self, from: data),
                  existing.contains(url.lastPathComponent) || isRetired(manifest.id) else {
                // A crash left an incomplete handoff. There is no concurrent
                // writer on startup. Unacknowledged originals remain on Watch.
                removeTemporary(url)
                continue
            }
            deliver(url, manifest: manifest)
        }
    }

    private func deliver(_ url: URL, manifest: TrackManifest) {
        guard receiving[url] == nil else { return }
        guard !isRetired(manifest.id) else {
            removeTemporary(url, meeting: manifest.id)
            if manifest.track.mic == .watch { onDiscardedFile?(manifest.id, manifest.track.id) }
            return
        }
        callbacks.enter()
        let task = Task(priority: .utility) {
            defer { callbacks.leave() }
            defer {
                if receiving[url] != nil {
                    removeTemporary(url, meeting: manifest.id)
                    endDelivery(url)
                }
            }
            do {
                let verified = try await io.verify(url, manifest: manifest)
                // A concurrent purge already removed the temporary file.
                guard receiving[url] != nil else { return }
                var meeting = manifest.meeting
                if verified.trimmedTail { meeting.interrupted = true }
                onFile?(meeting, manifest.track, verified)
            } catch {
                guard receiving[url] != nil else { return }
                if case AudioIntegrity.Failure.damaged = error {
                    onFailure?("Watch audio may be damaged. Keep the original on your Watch and retry the transfer.")
                } else {
                    onFailure?("Audio verification failed. Retry from the other device.")
                }
            }
        }
        let first = !isReceiving
        receiving[url] = (manifest.id, manifest.track.id, task)
        if first { onReceivingChanged?(true) }
    }

    private func endDelivery(_ url: URL) {
        if receiving.removeValue(forKey: url) != nil, !isReceiving {
            onReceivingChanged?(false)
        }
    }

    private nonisolated func receive(_ body: [String: Any], deferred: Bool) {
        callbacks.enter()
        defer { callbacks.leave() }
        if let data = body[Self.probeKey] as? Data {
            // A live probe alone cannot certify a saved recording. Only the
            // explicit retired set, checked again against the phone's index
            // by onDiscardedFile, can bypass the full file verification.
            guard !deferred, body.count == 1, data.count <= 256,
                  let probe = try? JSONDecoder().decode(ReceiptProbe.self, from: data),
                  isRetired(probe.meeting) else { return }
            submit { $0.onDiscardedFile?(probe.meeting, probe.track) }
            return
        }
        guard let data = body[Self.eventKey] as? Data,
              let event = try? JSONDecoder().decode(PeerEvent.self, from: data),
              !deferred || event.replayable else { return }
        // Save safe-to-replay commands before returning to WatchConnectivity.
        // Start, pause/resume, extension and active state never go to disk.
        let staged = event.replayable ? try? Self.stage(data, incoming: event) : nil
        #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT
        // Preserve FIFO with the other main-queue deliveries. Release our own
        // callback count after the durable write, before testing readiness.
        // Other pending callbacks and any unprocessed edits still block audio.
        if case .preset(let plan) = event, plan.id == WatchIntentWindow.meeting, !plan.cancelled {
            callbacks.enter()
            DispatchQueue.main.async { [self] in
                WatchDelayLab.first("applying", for: plan)
                apply(event, staged: staged)
                callbacks.leave()
                guard staged != nil, eventCommitted?(event) == true else {
                    WatchDelayLab.first("stageFailed", for: plan)
                    return
                }
                WatchDelayLab.first("applied", for: plan)
                onStandbyOpportunity?(plan)
            }
            return
        }
        #endif
        submit { transport in
            transport.apply(event, staged: staged)
            #if os(watchOS)
            if case .preset(let plan) = event, !plan.cancelled {
                transport.onStandbyOpportunity?(plan)
            }
            #endif
            if staged == nil && event.replayable {
                transport.onFailure?("Couldn’t save a backup of an incoming update. Check both devices.")
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message, deferred: false)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        #if WAXJOT_LOCAL_REFRESH && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && os(iOS)
        typealias Receipt = WatchIntentWindow.FailureReceipt
        if userInfo.count == 1, let data = userInfo[Receipt.wireKey] as? [String: Date] {
            let defaults = UserDefaults.standard
            guard let start = defaults.object(forKey: Receipt.prefix + "target") as? Date,
                  let saved = defaults.object(forKey: Receipt.prefix + "revision") as? Date,
                  Receipt.accepts(data, target: start, revision: saved) else { return }
            // A diagnostic cannot change readiness, acceptance or backup authority.
            defaults.set(data, forKey: Receipt.wireKey)
            return
        }
        #endif
        #if WAXJOT_DELAY_LAB && os(watchOS)
        let arrival = Date()
        if let sent = userInfo[WatchTrialKeys.prefix + "controlSent"] as? Date {
            UserDefaults.standard.set(sent, forKey: WatchTrialKeys.prefix + "controlSent")
            UserDefaults.standard.set(arrival, forKey: WatchTrialKeys.prefix + "controlReceived")
            return
        }
        if let data = userInfo[Self.eventKey] as? Data,
           case .preset(let plan)? = try? JSONDecoder().decode(PeerEvent.self, from: data) {
            WatchDelayLab.first("received", for: plan, at: arrival)
        }
        #endif
        receive(userInfo, deferred: true)
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if error != nil {
            let id = (fileTransfer.file.metadata?[Self.fileKey] as? Data)
                .flatMap { try? JSONDecoder().decode(TrackManifest.self, from: $0).id }
            submit { transport in
                if let id, transport.isRetired(id) { return }
                transport.onFailure?("Audio transfer failed. Your local copy is still available.")
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        if error != nil, let data = userInfoTransfer.userInfo[Self.eventKey] as? Data,
           let event = try? JSONDecoder().decode(PeerEvent.self, from: data), event.replayable {
            submit {
                if $0.retainForRetry(data) {
                    $0.onFailure?("Couldn’t sync an update. It will retry when the devices reconnect.")
                }
            }
        }
    }

    private nonisolated func notifyReady() {
        submit {
            $0.cancelRetiredTransfers()
            guard let session = $0.session else { return }
            #if os(watchOS)
            if let rgb = session.receivedApplicationContext[WaxAccent.preferenceKey] as? Int {
                let dual = session.receivedApplicationContext[Self.dualKey] as? Bool ?? false
                $0.onPreferences?(WaxAccent(saved: rgb), dual)
            }
            #endif
            $0.recoverEvents(outbound: session)
            $0.expediteReceipts(in: session)
            $0.onReady?()
            #if os(watchOS)
            if session.isReachable { $0.onStandbyOpportunity?(nil) }
            #endif
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        if error != nil {
            submit { $0.onFailure?("Couldn’t connect. Recording is still available locally.") }
        } else {
            notifyReady()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { notifyReady() }
    }

    #if os(iOS)
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { notifyReady() }
    #else
    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) { notifyReady() }
    #endif
}
