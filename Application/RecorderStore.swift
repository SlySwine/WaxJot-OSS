import AVFAudio
import Combine
import Foundation
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

@MainActor
final class RecorderStore: ObservableObject {
    @Published private(set) var index = LibraryIndex() {
        didSet {
            #if WAXJOT_DELAY_LAB && os(watchOS)
            // Covers delivery while the Watch scene was already active.
            markDelayForeground()
            #endif
            #if os(iOS)
            libraryRevision &+= 1
            #endif
        }
    }
    #if os(iOS)
    /// Invalidate search excerpts after a save, never on every recorder tick.
    private(set) var libraryRevision: UInt64 = 0
    #endif
    var meetings: [Meeting] { index.meetings }
    var presets: [Preset] { index.presets }
    var pendingCount: Int { index.pending.count }

    @Published private(set) var currentID: UUID?
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var endTime: Date?
    @Published var message: String?
    @Published private(set) var accent = WaxAccent.load()

    func chooseAccent(_ value: WaxAccent) {
        guard accent != value else { return }
        accent = value
        accent.save()
        #if os(watchOS)
        refreshDial()
        #else
        peer.syncPreferences(value, dual: dualCapture)
        #endif
    }
    @Published var language: String = UserDefaults.standard.string(forKey: "locale") ?? "en-US" {
        didSet { UserDefaults.standard.set(language, forKey: "locale") }
    }
    @Published var dualCapture = UserDefaults.standard.bool(forKey: "dual") {
        didSet {
            UserDefaults.standard.set(dualCapture, forKey: "dual")
            #if os(iOS)
            peer.syncPreferences(accent, dual: dualCapture)
            #endif
        }
    }
    #if os(watchOS)
    @Published var practice = !UserDefaults.standard.bool(forKey: "real") {
        didSet {
            UserDefaults.standard.set(!practice, forKey: "real")
            refreshDial()
            planNext()
        }
    }
    let device = Mic.watch
    func enableRecording() {
        guard !busy, currentID == nil, practice else { return }
        busy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await Capture.authorize(interactive: true)
            // Setting practice runs planNext synchronously. It must see a free
            // recorder if a saved meeting is already in the preparation window.
            self.busy = false
            guard granted else {
                self.warn(CaptureError.noPermission)
                return
            }
            self.message = "Practice off. Microphone access allowed."
            self.practice = false
        }
    }
    #else
    let practice = false
    let device = Mic.phone
    #endif

    let library = RecordingLibrary()
    let capture = Capture()
    let peer = Companion()
    let reminders = Reminders.shared
    var active = false
    #if os(iOS)
    @Published var standby: Preset?
    @Published var preparationLink: Preset?
    @Published var readyWatch: Preset?
    var lastReadiness = [UUID: (revision: Date, sent: Date)]()
    // Only these inhibited starts can be released by a saved Watch decision.
    // A failed schedule edit or cancellation must stay inhibited.
    var unsavedWatchRecoveries = [UUID: Date]()
    @Published var automaticBackupChecks = UserDefaults.standard.bool(forKey: "automaticBackupChecks")
    @Published var backupProbe: BackupProbe? = UserDefaults.standard.data(forKey: BackupProbe.requestID)
        .flatMap { try? JSONDecoder().decode(BackupProbe.self, from: $0) } {
        didSet {
            let data = backupProbe.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: BackupProbe.requestID)
        }
    }
    var preparingBackup = false
    var shortcutTimer: UUID?
    @Published private(set) var missingBackupSignal = false
    var audioSignalChecks: [UUID: Task<Void, Never>] = [:]
    #endif
    @Published private(set) var armedPreset: Preset?
    private var armedWake: Task<Void, Never>?
    private var preparationClock: PreparationClock?
    private var timeChange: AnyCancellable?
    var preparationTimeIsCurrent: Bool { preparationClock?.matches() == true }
    // Fail closed for a revoked timer whose index write could not complete.
    // Keep the old revision visible so the user or WCSession can retry.
    var suppressedStarts = Set<UUID>()
    var scheduleTimer: Task<Void, Never>?
    var pendingStart: UUID?
    var latestPeerPause: Date?
    var peerControl = PeerControl()
    var peerPause = PeerPause()
    @Published var otherID: UUID?
    @Published var otherPaused: Bool?
    var recordOnWatch: Bool { device == .phone && otherID != nil }
    var twoMics: Bool { currentID != nil && otherID == currentID && !practice }
    var microphoneStatus: MicStatus {
        MicStatus(device: device, session: currentID, confirmed: confirmed, paused: paused,
                  other: otherID, otherPaused: otherPaused, requested: requestedPeer)
    }
    var stoppingPeer: Bool { otherID.map(index.pendingStops.contains) ?? false }
    var peerName: String { device == .watch ? "iPhone" : "Watch" }
    @Published var requestedPeer = false
    @Published private(set) var confirmed = false
    // Encoded silence advances the recorder clock. It proves the writer
    // is alive, but must not suppress the user's missed-start warning.
    private var hasRecordingBytes = false
    @Published var blocked = false
    // Only a failed launch can be replayed. A live writer's commit failure
    // must never cause an in-memory library to be replaced on unlock.
    private var startupPending = false
    private var startupWarning: String?
    private var clock: Task<Void, Never>?
    private var recording: CaptureJournal?
    @Published var recoveryQueue: [CaptureJournal] = []
    @Published var recoveringID: UUID?
    var recoveryWork: Task<Void, Never>?
    var failedRecovery = Set<UUID>()
    private var startedTick = Date()
    private var lastAdvance = Date()
    private var currentOffset: TimeInterval = 0
    private var nextCapacityCheck: TimeInterval = 0
    private var lowSpaceWarning = false
    #if os(watchOS)
    var watchRefresh = WatchPreparation()
    var deliveryPreparation: Task<Void, Never>?
    private var reconnectCompletion: Task<Void, Never>?
    private var launchObservation: AnyCancellable?
    // When storage is exhausted the failure itself may not fit on disk.
    var unsavedWatchFailure: (id: UUID, revision: Date, reason: WatchStandbyFailure)?
    @Published private(set) var charge = RecordingCharge()
    private var enabledChargeMonitoring = false
    #endif
    #if os(iOS)
    @Published var preferWhisper = UserDefaults.standard.bool(forKey: "preferWhisper") {
        didSet { UserDefaults.standard.set(preferWhisper, forKey: "preferWhisper") }
    }
    @Published var processingSetup: ProcessingSetup?
    @Published var pairedSite: PairedSite?
    @Published var processingAccessUnavailable = false
    var verifySetupOnUnlock = false
    var accountObservation: AnyCancellable?
    private var protectedObservation: AnyCancellable?
    let phoneWork = PhoneWork()
    var processing: [UUID: Task<Void, Never>] = [:]
    @Published var transcriptionProgress: [UUID: Double] = [:]
    var backlog: [UUID] = []
    var confirmedWatchCapture: UUID?
    var watchTransferWake: Task<Void, Never>?
    var audioExpiryWake: Task<Void, Never>?
    var nextAudioExpiry: Date?
    private var clockObservation: AnyCancellable?
    #endif

    init() {
        #if os(watchOS)
        // A staged booking can arrive during openLibrary(), before SwiftUI
        // connects the WatchKit delegate. Recheck the current schedule once
        // launch finishes, including launches that never display a scene.
        launchObservation = NotificationCenter.default
            .publisher(for: WKApplication.didFinishLaunchingNotification)
            .first()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.requestPreparationWake() }
            }
        #endif
        timeChange = NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.startupPending, !self.presets.isEmpty else { return }
                    self.planNext()
                }
            }
        #if os(iOS)
        // Never replace a confirmed color with a transient launch-time icon.
        accent = WaxAccent.restoredPhoneColor(iconName: UIApplication.shared.alternateIconName)
        clockObservation = NotificationCenter.default
            .publisher(for: UIApplication.significantTimeChangeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cancelAudioExpiry()
                    self?.expireAudio()
                }
            }
        protectedObservation = NotificationCenter.default
            .publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.expireAudio()
                    guard self.startupPending || self.processingAccessUnavailable ||
                            self.verifySetupOnUnlock else { return }
                    self.retryProtectedStartup()
                    guard !self.blocked else { return }
                    if self.active {
                        self.resumeRecovery()
                        self.planNext()
                    }
                    self.processNext()
                }
            }
        #endif
        capture.onEnd = { [weak self] success in
            // The system can complete the entire file before our scene wakes.
            if let self, let plan = self.armedPreset {
                if plan.start > Date() {
                    self.disarmRecorder(failure: .interrupted)
                    // A call or a microphone route change may finish before
                    // the appointment. Keep the foreground fallback, without
                    // immediately trying to reopen an interrupted session.
                    self.planNext(tryImmediately: false)
                    if !self.blocked {
                        self.message = "Timed start interrupted. Keep WaxJot open through the start or reopen it to prepare again."
                    }
                    return
                }
                self.promotePrepared(interrupted: !success)
                // Promotion can finish an elapsed timer and immediately
                // start the following booking. This callback belongs to A.
                guard self.currentID == plan.id else { return }
            }
            self?.finish(interrupted: !success)
        }
        capture.onRouteLoss = { [weak self] in self?.warn(CaptureError.microphoneRoute) }
        configurePeer()
        openLibrary()
    }

    /// Class C data remains accessible after a normal relock. Attempt the
    /// reads themselves, even on a cold background delivery.
    private func openLibrary() {
        if let startupWarning, message == startupWarning { message = nil }
        do {
            let loaded = try library.load()
            if try !library.reconcilePublications(in: loaded) {
                message = "Some temporary files couldn’t be safely removed. Reopen WaxJot to retry."
            }
            var migrated = loaded
            #if os(iOS)
            migrated.separateRestoredText()
            #endif
            migrated.applyRetention(on: device)
            if migrated != loaded {
                try library.write(migrated, to: library.indexURL)
            }
            index = migrated
            blocked = false
            cleanUp()
            try recover()
        } catch {
            blocked = true
            startupPending = true
            startupWarning = error is DecodingError
                ? "A saved library record couldn’t be read. WaxJot won’t replace it."
                : "WaxJot couldn’t open the library safely. Unlock your device and try again."
            message = startupWarning
            return
        }
        startupPending = false
        startupWarning = nil
        #if os(watchOS)
        refreshDial()
        let retired = index.finished.subtracting(meetings.map(\.id))
            .subtracting(recoveryQueue.map(\.meeting.id))
        #else
        PhoneBackupActivity.shared.cleanupOrphans()
        loadProcessingAccess()
        expireAudio()
        WhisperProcessor.pruneCheckpoints(keeping: Set(index.meetings.filter { $0.transcript.isEmpty }
            .flatMap { $0.tracks.map(\.id) }))
        backlog = meetings.filter { $0.workToResume != nil }.map(\.id)
        for row in meetings where row.transcript.isEmpty { checkAudioSignal(row.id, onLaunch: true) }
        let retired = Set(meetings.filter(\.audioRetired).map(\.id))
        #endif
        // Never reconcile notifications or acknowledge Watch transfers
        // against the empty placeholder that precedes a successful load.
        configureReminders()
        peer.purgeAudio(for: retired.union(index.deleted))
        peer.activate()
        #if os(watchOS)
        requestPreparationWake()
        #endif
    }

    func retryProtectedStartup() {
        if startupPending {
            openLibrary()
            return
        }
        #if os(iOS)
        guard !blocked else { return }
        if processingAccessUnavailable || (verifySetupOnUnlock && UIApplication.shared.isProtectedDataAvailable) {
            loadProcessingAccess()
        }
        #endif
    }

    #if WAXJOT_DELAY_LAB && os(watchOS)
    private func markDelayForeground() {
        guard active else { return }
        let now = Date()
        for plan in presets where plan.usesFiveMinuteWatchStandby && !plan.cancelled &&
            now.timeIntervalSince(plan.revision) >= 0 && now < plan.end {
            WatchDelayLab.first("foreground", for: plan, at: now)
        }
    }
    #endif

    func setActive(_ isActive: Bool) {
        let changed = active != isActive
        active = isActive
        #if WAXJOT_DELAY_LAB && os(watchOS)
        markDelayForeground()
        #endif
        #if os(iOS)
        if !isActive {
            cancelAudioExpiry()
            watchTransferWake?.cancel()
            watchTransferWake = nil
            if !phoneWork.hasTime && !phoneWork.mayFinishRequest { suspendProcessing() }
            updateProcessingTime()
        }
        #endif
        if isActive {
            #if os(watchOS)
            watchRefresh.enteredForeground()
            #endif
            retryProtectedStartup()
            guard !blocked else { return }
            #if os(iOS)
            expireAudio()
            flushPeerRemovals()
            #endif
            peer.retryPendingDeliveries()
            if !index.awaitingDeletion.isEmpty { cleanUp() }
            if let endTime, endTime.timeIntervalSinceNow <= 0 { stop() }
            if changed, currentID != nil { tick() }
            resumeRecovery()
            #if os(watchOS)
            refreshDial()
            #else
            processNext()
            #endif
        } else { recoveryWork?.cancel() }
        if changed, currentID != nil { restartClock() }
        if !startupPending { planNext() }
    }

    @discardableResult func commit(_ edit: (inout LibraryIndex) -> Void) -> Bool {
        guard !blocked else { return false }
        var proposed = index
        edit(&proposed)
        do {
            try library.write(proposed, to: library.indexURL)
            index = proposed
            #if os(iOS)
            scheduleAudioExpiry()
            #endif
            return true
        } catch {
            message = "Changes couldn’t be saved. \(error.localizedDescription)"
            return false
        }
    }

    func audioURL(_ track: RecordingTrack) -> URL { library.url(track) }

    func start(preset: Preset? = nil) {
        begin(preset: preset, interactive: true)
    }

    #if os(iOS)
    /// Only the foreground scheduler or a live system recording action can
    /// enter this path. No prior Watch decision or long-lived audio lease.
    @discardableResult
    func startCalendarRecording(_ plan: Preset, fromShortcut: Bool) -> Bool {
        guard plan.usesCalendarStart, automaticBackupChecks, !startupPending, !practice,
              !busy, !blocked, currentID == nil, pendingStart == nil, recording == nil, armedPreset == nil,
              !suppressedStarts.contains(plan.id), (!fromShortcut || !Task.isCancelled),
              AVAudioApplication.shared.recordPermission == .granted,
              fromShortcut ? (preparingBackup && PhoneBackupActivity.shared.isActive(id: plan.id))
                           : (active && !preparingBackup) else { return false }
        do {
            guard try library.readJournal() == nil else { return false }
            var next = index
            guard next.claimShortcut(for: plan, at: .now), commit({ $0 = next }) else { return false }
            let now = Date()
            let trackID = UUID()
            let entry = CaptureJournal(
                meeting: Meeting(id: plan.id, title: plan.title, started: now, language: language),
                track: RecordingTrack(id: trackID, mic: .phone, started: now, duration: 0,
                                      fileName: trackID.uuidString + ".aac"))
            recoveryWork?.cancel()
            suspendProcessing()
            try library.write(entry, to: library.activeURL)
            try capture.begin(url: audioURL(entry.track), end: plan.end, shortcutBackup: fromShortcut,
                              calendarStart: plan.start)
            if fromShortcut { shortcutTimer = plan.id }
            recording = entry
            requestedPeer = false
            peerPause = PeerPause()
            message = nil
            beginClock(id: plan.id, until: plan.end)
            coordinateStart(id: plan.id, preset: plan, fromPeer: false, at: now)
            reconcileReminders()
            return true
        } catch {
            preserveUnverifiedRecording()
            recordBackupEvent(.phoneUnavailable, id: plan.id)
            warn(error)
            resumeRecovery()
            processNext()
            return false
        }
    }
    #endif

    /// A scheduled recorder owns the journal but is not shown as recording.
    /// Only the audio hardware receives the start deadline. The Swift task
    /// updates controls and monitors actual bytes when the app can run.
    #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_WATCH_INTENT && WAXJOT_WATCH_MIX && WAXJOT_INPUT_RETRY
    var trialCaptureIdle: Bool {
        guard !startupPending, recording == nil else { return false }
        do { return try library.readJournal() == nil }
        catch { return false }
    }
    #endif

    @discardableResult
    func prepareRecorder(_ plan: Preset, fromWatchWake: Bool = false, fromShortcut: Bool = false) -> Bool {
        guard !WatchIntentWindow.isRetiredFixture(plan.id) else { return false }
        #if os(watchOS)
        #if WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        if plan.id == WatchIntentWindow.meeting && !WatchIntentTrial.isExecuting { return false }
        #endif
        guard active || ((fromWatchWake || capture.retainingInput) && plan.prepareEarly == true &&
                         plan.start.timeIntervalSinceNow <= Preset.earlyLead) else { return false }
        guard !index.pendingStops.contains(plan.id),
              !plan.usesPhoneBackup || (otherID != plan.id && !peerControl.isClosed(plan.id))
        else { return false }
        #else
        guard !WatchIntentWindow.isLocalFixture(plan.id) else { return false }
        if fromShortcut {
            guard automaticBackupChecks, preparingBackup, plan.usesPhoneBackup,
                  PhoneBackupActivity.shared.isActive(id: plan.id),
                  let current = index.nextShortcutBackup(at: .now),
                  current.id == plan.id, current.revision == plan.revision else { return false }
        } else if !active && !capture.retainingInput { return false }
        if plan.usesPhoneBackup && !watchFailed(plan) { return false }
        #endif
        guard !suppressedStarts.contains(plan.id),
              plan.mayPrepare(on: device, at: .now, in: index), !practice, !busy, !blocked,
              !startupPending, currentID == nil, pendingStart == nil, recording == nil,
              armedPreset == nil else { return false }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            #if os(watchOS)
            if plan.usesPhoneBackup && AVAudioApplication.shared.recordPermission == .denied {
                reportWatchStandby(plan, ready: false, failure: .microphoneDenied)
            }
            #else
            recordBackupEvent(.microphoneDenied, id: plan.id)
            #endif
            return false
        }
        let trackID = UUID()
        let scheduled = CaptureJournal(
            meeting: Meeting(id: plan.id, title: plan.title, started: plan.start, language: language),
            track: RecordingTrack(id: trackID, mic: device, started: plan.start, duration: 0,
                                  fileName: trackID.uuidString + ".aac"),
            standbyCreatedAt: .now
        )
        do {
            guard try library.readJournal() == nil else { return false }
            #if os(iOS)
            if fromShortcut {
                var next = index
                guard next.claimShortcut(for: plan, at: .now), commit({ $0 = next }) else { return false }
            }
            #endif
            do {
                try library.write(scheduled, to: library.activeURL)
            } catch {
                #if os(watchOS)
                // An unreadable journal may represent an existing capture.
                // Report only known storage exhaustion on a *new* write.
                if plan.usesPhoneBackup && (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                    reportWatchStandby(plan, ready: false, failure: .lowStorage)
                }
                #endif
                throw error
            }
            do {
                #if WAXJOT_DELAY_LAB && os(watchOS)
                WatchDelayLab.first("preparing", for: plan, preparingForeground: active)
                #endif
                try capture.begin(url: audioURL(scheduled.track), end: plan.end,
                                  scheduledStart: plan.start, shortcutBackup: fromShortcut)
                #if WAXJOT_DELAY_LAB && os(watchOS)
                WatchDelayLab.first("ready", for: plan)
                #endif
            } catch {
                preserveUnverifiedRecording()
                #if os(watchOS)
                // No timer was submitted. Only the already requested Watch
                // refresh may try again, after recovery proved no file remains.
                if case CaptureError.handoffPreparation = error,
                   capture.handoffCanRetry, !blocked, !practice, !active,
                   !suppressedStarts.contains(plan.id),
                   !recoveryQueue.contains(where: { $0.meeting.id == plan.id }),
                   try library.readJournal() == nil,
                   try library.byteCountIfPresent(at: audioURL(scheduled.track)) == nil {
                    watchRefresh.deferFailedHandoff(plan, at: .now)
                }
                if plan.usesPhoneBackup {
                    let reason: WatchStandbyFailure
                    switch error {
                    case CaptureError.noStorage: reason = .lowStorage
                    case CaptureError.microphoneRoute: reason = .inputUnavailable
                    default: reason = .timerRefused
                    }
                    reportWatchStandby(plan, ready: false, failure: reason)
                }
                #endif
                throw error
            }
            preparationClock = PreparationClock()
            recording = scheduled
            armedPreset = plan
            message = nil
            #if os(watchOS)
            watchRefresh.markAttempted(plan)
            reportWatchStandby(plan, ready: true)
            // The foreground settling retry can succeed after planNext's
            // deferred scheduling has already run. Cover that path too.
            requestPreparationWake()
            #else
            standby = nil
            if fromShortcut { shortcutTimer = plan.id }
            recordBackupEvent(.phoneReady, id: plan.id)
            #endif
            // Retire the preparation prompt as soon as a timer is held.
            // The start warning stays until actual audio is confirmed.
            reconcileReminders()
            armedWake = Task { @MainActor [weak self] in
                do {
                    while plan.start > Date() {
                        try await Task.sleep(for: .seconds(min(86_400, max(0, plan.start.timeIntervalSinceNow))), tolerance: .zero)
                    }
                } catch { return }
                guard let self, !Task.isCancelled, self.armedPreset?.id == plan.id else { return }
                self.promotePrepared()
            }
            #if os(iOS)
            if fromShortcut {
                PhoneBackupActivity.shared.update(id: plan.id, recording: false, paused: false, end: plan.end)
                return armedPreset?.id == plan.id
            }
            #endif
            return true
        } catch {
            #if os(iOS)
            recordBackupEvent(.phoneUnavailable, id: plan.id)
            #endif
            message = "Timed start unavailable. Open WaxJot at the meeting or use the reminder."
            return false
        }
    }

    /// A Watch in the background may be unable to reopen its microphone.
    /// Refresh a title without releasing a still-valid hardware reservation.
    func updatePreparedTitle(_ updated: Preset) {
        guard let previous = armedPreset, updated.keepsReservation(of: previous),
              updated.mayPrepare(on: device, at: Date(), in: index), preparationTimeIsCurrent,
              var journal = recording, journal.meeting.id == updated.id else { return }
        journal.meeting.title = updated.title
        do {
            try library.write(journal, to: library.activeURL)
            recording = journal
            armedPreset = updated
            #if os(watchOS)
            watchRefresh.markAttempted(updated)
            reportWatchStandby(updated, ready: true)
            #endif
        } catch {
            // Normal replanning will reject the stale revision.
            message = "Couldn’t update the prepared recording. Check readiness again."
        }
    }

    /// Stopping a pending native timer must be synchronous. Do not delete a
    /// file with bytes if a cancellation races the first audio frame.
    func disarmRecorder(failure: WatchStandbyFailure? = nil) {
        guard let plan = armedPreset, let entry = recording else { return }
        armedWake?.cancel()
        armedWake = nil
        preparationClock = nil
        armedPreset = nil
        recording = nil
        capture.close()
        #if os(watchOS)
        reportWatchStandby(plan, ready: false, failure: failure)
        #else
        endBackupActivity(plan.id)
        if presets.contains(where: { $0.id == plan.id && $0.revision == plan.revision }) {
            recordBackupEvent(failure == nil ? .phoneReleased : .interrupted, id: plan.id)
        }
        #endif
        do {
            if (try library.byteCountIfPresent(at: audioURL(entry.track)) ?? 0) > 0 {
                preserveUnverifiedRecording()
                resumeRecovery()
            } else {
                try library.discard(entry.track)
                try library.clearJournal()
            }
        } catch {
            blocked = true
            message = "Couldn’t clear standby. Reopen WaxJot to check the recording."
        }
        reconcileReminders()
    }

    #if os(watchOS)
    /// The hardware deadline can pass while both the UI clock and the
    /// recorder delegate are suspended. Use the current (possibly extended)
    /// deadline and the journal's track, never a deadline from an old wake.
    private var expiredWatchTrack: UUID? {
        guard !practice, let journal = recording, journal.standbyCreatedAt != nil else { return nil }
        if let plan = armedPreset {
            guard plan.id == journal.meeting.id, plan.end.timeIntervalSinceNow <= 0 else { return nil }
        } else {
            guard currentID == journal.meeting.id, let endTime, endTime.timeIntervalSinceNow <= 0 else { return nil }
        }
        return journal.track.id
    }

    /// A reconnect may be the only callback before watchOS sleeps again.
    /// Don't announce expired captures as live. Leave the callback group
    /// before waiting on it, then recheck identity and deadline after edits.
    func settleElapsedCaptureOnReconnect() -> Bool {
        guard let track = expiredWatchTrack else { return false }
        guard reconnectCompletion == nil, !blocked, !busy, !active else { return true }
        reconnectCompletion = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { reconnectCompletion = nil }
            guard await peer.finishPendingScheduleChanges(), !Task.isCancelled,
                  peer.canPrepareAfterDelivery, expiredWatchTrack == track else { return }
            finishElapsedWatchCapture()
            await peer.finishPreparingWatchTransfers()
        }
        return true
    }

    func finishElapsedWatchCapture() {
        guard !blocked, !busy, !active, expiredWatchTrack != nil else { return }
        if armedPreset != nil {
            promotePrepared()
        } else {
            finish(interrupted: false, origin: .elapsedTimer)
        }
    }
    #endif

    func promotePrepared(interrupted: Bool = false) {
        guard let plan = armedPreset, plan.start.timeIntervalSinceNow <= 0 else { return }
        guard preparationTimeIsCurrent else { planNext(); return }
        guard !practice, !blocked, !suppressedStarts.contains(plan.id),
              !index.deleted.contains(plan.id), !index.finished.contains(plan.id),
              presets.contains(where: { $0.id == plan.id && !$0.cancelled && $0.revision == plan.revision }),
              currentID == nil, recording?.meeting.id == plan.id else { disarmRecorder(); return }
        armedWake?.cancel()
        armedWake = nil
        preparationClock = nil
        armedPreset = nil
        requestedPeer = false
        peerPause = PeerPause()
        #if os(iOS)
        suspendProcessing()
        #endif
        beginClock(id: plan.id, until: plan.end)
        #if os(iOS)
        reconcileReminders()
        #endif
        if plan.end.timeIntervalSinceNow <= 0 {
            // A late delegate callback can be the only indication that
            // this appointment ended unsuccessfully. Never chain that input.
            finish(interrupted: interrupted, origin: .elapsedTimer)
            return
        }
        coordinateStart(id: plan.id, preset: plan, fromPeer: false, at: .now)
        tick()
    }

    /// A complication URL and the microphone permission sheet may precede scene activation.
    /// Wait only for this specific command, never for a later unrelated app launch.
    private func awaitActivation(for id: UUID, until deadline: ContinuousClock.Instant) async -> Bool {
        while !active && pendingStart == id && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return active && pendingStart == id && ContinuousClock.now < deadline
    }

    func begin(preset: Preset?, interactive: Bool, peerID: UUID? = nil, peerSent: Date? = nil) {
        if let preset, WatchIntentWindow.isLocalFixture(preset.id) { return }
        if let peerID, WatchIntentWindow.isLocalFixture(peerID) { return }
        guard !blocked, !busy, currentID == nil else { return }
        #if os(watchOS)
        if let backup = confirmedPhoneBackup, peerID == nil, preset == nil || preset?.id == backup.id {
            message = "iPhone backup is recording. Use Stop on iPhone to end it."
            return
        }
        #endif
        if let preset, preset.usesPhoneBackup, otherID == preset.id || peerControl.isClosed(preset.id) { return }
        if let id = preset?.id ?? peerID, suppressedStarts.contains(id) { return }
        if let preset, !Admission.canStart(preset, at: Date(), index: index, automatic: !interactive && peerID == nil, device: device) {
            message = "That meeting is unavailable, has ended, or was already stopped."
            return
        }
        if let ready = armedPreset {
            if ready.start.timeIntervalSinceNow <= 0 {
                promotePrepared()
                return
            }
            // A manual recording wins over a future standby. On Stop, the
            // saved schedule can be prepared again if it is still upcoming.
            #if os(watchOS)
            watchRefresh.releaseForPreemption(ready)
            #endif
            disarmRecorder()
            guard !blocked else { return }
        }
        let id = peerID ?? preset?.id ?? UUID()
        message = nil
        if practice {
            guard interactive, peerID == nil else { return }
            beginClock(id: id, until: nil)
            return
        }
        busy = true
        recoveryWork?.cancel()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        #if os(iOS)
        suspendProcessing()
        #endif
        pendingStart = id
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.pendingStart = nil
                self.busy = false
                if self.currentID == nil {
                    if peerID != nil, !self.index.finished.contains(id) {
                        self.peer.send(.state(id, false, terminal: false), live: true)
                    }
                    self.planNext()
                    self.resumeRecovery()
                    #if os(iOS)
                    self.processNext()
                    #endif
                }
            }
            if !self.active {
                guard interactive, await self.awaitActivation(for: id, until: deadline) else { return }
            }
            guard self.pendingStart == id, ContinuousClock.now < deadline else { return }
            let needsPermission = AVAudioApplication.shared.recordPermission == .undetermined
            let granted = await Capture.authorize(interactive: interactive)
            if interactive, granted, !self.active {
                let limit = needsPermission ? ContinuousClock.now.advanced(by: .seconds(2)) : deadline
                guard await self.awaitActivation(for: id, until: limit) else { return }
            }
            guard self.pendingStart == id, !self.index.finished.contains(id),
                  !self.index.deleted.contains(id), !self.practice, !self.blocked,
                  needsPermission || ContinuousClock.now < deadline else { return }
            guard granted else { self.warn(CaptureError.noPermission); return }
            #if os(watchOS)
            if let backup = self.confirmedPhoneBackup, peerID == nil, preset == nil || preset?.id == backup.id { return }
            #endif
            if let preset, preset.usesPhoneBackup,
               self.otherID == preset.id || self.peerControl.isClosed(preset.id) { return }
            if let preset, !Admission.canStart(preset, at: Date(), index: self.index, automatic: !interactive && peerID == nil, device: self.device) { return }
            if peerID != nil {
                guard let peerSent, self.peerControl.acceptsStart(id, sent: peerSent,
                    end: preset?.end, revision: preset?.revision, now: Date(),
                    index: self.index, dual: self.dualCapture) else { return }
            }
            guard self.active else { return }
            do {
                let now = Date()
                let title = preset?.title ?? now.formatted(date: .abbreviated, time: .shortened)
                let meet = Meeting(id: id, title: title, started: now, language: self.language)
                let trackID = UUID()
                let track = RecordingTrack(id: trackID, mic: self.device, started: now, duration: 0, fileName: "\(trackID).aac")
                let entry = CaptureJournal(meeting: meet, track: track)
                try self.library.write(entry, to: self.library.activeURL)
                try self.capture.begin(url: self.audioURL(track), end: preset?.end)
                self.recording = entry
                self.requestedPeer = peerID != nil
                self.peerPause = PeerPause()
                self.beginClock(id: id, until: preset?.end)
                self.coordinateStart(id: id, preset: preset, fromPeer: peerID != nil, at: now)
            } catch {
                self.preserveUnverifiedRecording()
                self.warn(error)
            }
        }
    }

    private func coordinateStart(id: UUID, preset: Preset?, fromPeer: Bool, at now: Date) {
        if !fromPeer, preset.map({ $0.target == .both }) ?? dualCapture {
            let dispatched = peer.send(.start(id, now, preset?.end, revision: preset?.revision), live: true)
            requestedPeer = dispatched || preset?.target == .both
            if !dispatched { message = "\(peerName) unavailable. Check the local recording." }
        }
        // The two independent timers share a Stop, never a remote Start.
        peerControl.coordinatedID = (requestedPeer || preset?.usesPhoneBackup == true) ? id : nil
    }

    private func beginClock(id: UUID, until end: Date?) {
        elapsed = 0
        nextCapacityCheck = 0
        lowSpaceWarning = false
        currentOffset = 0
        startedTick = Date()
        lastAdvance = startedTick
        paused = false
        currentID = id
        endTime = end
        confirmed = false
        hasRecordingBytes = false
        latestPeerPause = nil
        scheduleTimer?.cancel()
        #if os(iOS)
        standby = nil
        missingBackupSignal = false
        confirmedWatchCapture = !practice && otherID == id ? id : nil
        #endif
        #if os(watchOS)
        refreshDial()
        reminders.cancelWatchAlertTest()
        if practice { WKInterfaceDevice.current().play(.start) }
        else { monitorCharge(true) }
        #endif
        restartClock()
    }

    private func nextTick() -> RecordingClock? {
        RecordingClock.next(active: active, practice: practice, confirmed: confirmed || (hasRecordingBytes && elapsed >= 4),
                            paused: paused, remaining: endTime?.timeIntervalSinceNow)
    }

    private func restartClock() {
        clock?.cancel()
        clock = nil
        guard let id = currentID, nextTick() != nil else { return }
        clock = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.currentID == id, let next = self?.nextTick() {
                do { try await Task.sleep(for: next.delay, tolerance: next.tolerance) }
                catch { break }
                guard !Task.isCancelled, self?.currentID == id else { break }
                self?.tick()
            }
        }
    }

    #if os(watchOS)
    private func monitorCharge(_ enabled: Bool) {
        guard (enabled && !charge.warned) || enabledChargeMonitoring else { return }
        let watch = WKInterfaceDevice.current()
        if enabled, !watch.isBatteryMonitoringEnabled {
            watch.isBatteryMonitoringEnabled = true
            enabledChargeMonitoring = true
        } else if !enabled, enabledChargeMonitoring {
            watch.isBatteryMonitoringEnabled = false
            enabledChargeMonitoring = false
        }
    }

    private func checkCharge() {
        guard confirmed, !paused, !practice, !charge.warned else { return }
        let watch = WKInterfaceDevice.current()
        if charge.sample(level: watch.batteryLevel, unplugged: watch.batteryState == .unplugged) {
            monitorCharge(false)
        }
    }
    #endif

    private func updateEndReminder(_ id: UUID, end: Date) {
        #if os(iOS)
        // Retire the missed-start warning on confirmation without adding
        // an end notification for a successful calendar recording.
        if presets.contains(where: { $0.id == id && $0.usesCalendarStart }) {
            reminders.cancel(id)
            return
        }
        #endif
        reminders.started(id, end: end)
    }

    private func tick() {
        guard let id = currentID else { return }
        if let endTime, endTime.timeIntervalSinceNow <= 0 { stop(); return }
        guard !paused else { return }
        if practice {
            elapsed = currentOffset + max(0, -startedTick.timeIntervalSinceNow)
            return
        }
        if let entry = recording {
            let previous = elapsed
            elapsed = capture.position
            if elapsed >= nextCapacityCheck {
                nextCapacityCheck = elapsed + 60
                let budget = RecordingBudget.current(at: library.folder)
                if budget.mustFinish {
                    finish(interrupted: true)
                    message = "Storage is almost full. Recording stopped here. Check the saved portion and any other microphone."
                    return
                }
                if !lowSpaceWarning, budget.shortOnSpace || !budget.fits(endTime?.timeIntervalSinceNow ?? 0) {
                    lowSpaceWarning = true
                    message = "Low storage. This recording may stop early."
                }
                #if os(watchOS)
                checkCharge()
                #endif
            }
            if elapsed > previous { lastAdvance = Date() }
            if !hasRecordingBytes && capture.hasWritten(to: audioURL(entry.track)) {
                hasRecordingBytes = true
            }
            if !confirmed && hasRecordingBytes && capture.hasSignal() {
                confirmed = true
                if let endTime { updateEndReminder(id, end: endTime) }
                #if os(iOS)
                missingBackupSignal = false
                recordBackupEvent(.phoneRecording, id: id)
                updateBackupActivity()
                #endif
                #if os(watchOS)
                checkCharge()
                WKInterfaceDevice.current().play(.start)
                #endif
                peer.send(.state(id, true, Date()), live: true)
                peer.send(.pauseState(id, paused), live: true)
            }
            #if os(iOS)
            if shortcutTimer == id, hasRecordingBytes, !confirmed, elapsed >= 3, !missingBackupSignal {
                missingBackupSignal = true
                updateBackupActivity()
            }
            #endif
            if -lastAdvance.timeIntervalSinceNow > 6 || (!hasRecordingBytes && -startedTick.timeIntervalSinceNow > 15) {
                finish(interrupted: true)
            }
        }
    }

    func togglePause() {
        setPaused(!paused, local: true)
    }

    func setPaused(_ value: Bool, local: Bool) {
        guard let id = currentID, value != paused, !busy else { return }
        if let endTime, endTime.timeIntervalSinceNow <= 0 { stop(); return }
        guard value || practice || active else {
            message = "Open WaxJot to resume recording."
            return
        }
        do {
            if practice {
                if value { tick(); currentOffset = elapsed } else { startedTick = Date() }
            } else if value {
                elapsed = max(elapsed, capture.position)
                capture.pause()
            } else {
                guard !RecordingBudget.current(at: library.folder).mustFinish else {
                    finish(interrupted: true)
                    warn(CaptureError.noStorage)
                    return
                }
                try capture.resume(until: endTime)
                lastAdvance = Date()
                if !confirmed { startedTick = lastAdvance }
            }
            paused = value
            restartClock()
            #if os(iOS)
            updateBackupActivity()
            #endif
            #if os(watchOS)
            if !practice {
                monitorCharge(!paused)
                if !paused { checkCharge() }
            }
            #endif
            if local && !practice && peerControl.owesStop(id, other: otherID, requested: requestedPeer) {
                if otherID == id { otherPaused = nil }
                let stamp = Date()
                let generation = peerPause.localChange(paused: value, at: stamp)
                if !peer.send(.pause(id, value, stamp, generation: generation), live: true) {
                    peerPause.abandonReply(stamp)
                    message = "Changed here only. Check \(peerName)."
                } else {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        guard let self, self.currentID == id, self.peerPause.awaiting == stamp else { return }
                        self.peerPause.abandonReply(stamp)
                        self.message = "\(self.peerName) didn’t confirm. Check both microphones."
                    }
                }
            } else if !local && !practice && otherID == id {
                otherPaused = value
            }
            #if os(watchOS)
            refreshDial()
            #endif
        } catch { warn(error) }
    }

    func stop() {
        if let id = pendingStart, currentID == nil, !practice {
            pendingStart = nil
            if otherID == id || presets.contains(where: { $0.id == id && ($0.target == .both || $0.usesPhoneBackup) }) {
                sendStop(id)
            }
            return
        }
        if let otherID, currentID == nil, !busy {
            sendStop(otherID)
            return
        }
        finish(interrupted: false)
    }

    private func nextPreparedTimer(after id: UUID, end: Date) -> Preset? {
        let now = Date()
        #if os(iOS)
        guard shortcutTimer == nil,
              let next = index.followingPhoneTimer(after: id, endedAt: end, now: now),
              !suppressedStarts.contains(next.id) else { return nil }
        #else
        // A queued edit might be a cancellation. A reachable phone is
        // unnecessary once WatchConnectivity has drained its inbox.
        guard peer.canPrepareAfterDelivery,
              let next = index.followingWatchTimer(after: id, endedAt: end, now: now),
              watchRefresh.candidate(in: index, excluding: suppressedStarts, at: now) == next,
              !peerControl.isClosed(next.id), otherID != next.id else { return nil }
        #endif
        return next
    }

    private func completeHandoff(after id: UUID, end: Date, to plan: Preset) {
        guard nextPreparedTimer(after: id, end: end) == plan else { return }
        #if os(watchOS)
        // Share the one-attempt rule with refresh and delivery callbacks.
        guard watchRefresh.claim(in: index, excluding: suppressedStarts, at: .now) == plan else { return }
        #endif
        prepareRecorder(plan)
    }

    /// A local timer that elapsed before promotion may pass its own
    /// microphone on, but cannot stop a peer that extended independently.
    enum FinishOrigin { case local, elapsedTimer, peer, yieldingToWatch }

    func finish(interrupted: Bool, origin: FinishOrigin = .local) {
        guard let id = currentID else { return }
        let yieldingToWatch = origin == .yieldingToWatch
        // Carry the live input only across a normal scheduled end. This
        // entire transition is synchronous, including the save and recheck.
        let ending = endTime
        var following: Preset?
        var savedTimer = false
        if !active, !interrupted, origin == .local || origin == .elapsedTimer, !practice, !paused, !blocked,
           let ending, recording?.standbyCreatedAt != nil {
            following = nextPreparedTimer(after: id, end: ending)
        }
        clock?.cancel()
        clock = nil
        #if os(watchOS)
        monitorCharge(false)
        if charge.warned { charge = RecordingCharge() }
        #endif
        if !practice {
            if !paused { elapsed = max(elapsed, capture.position) }
            if following != nil { capture.closeForHandoff() }
            else { capture.close() }
        }
        let entry = recording
        let failedScheduledStart = interrupted && !confirmed && !practice && origin == .local &&
            (endTime?.timeIntervalSinceNow ?? 0) > 0
        #if os(iOS)
        let watchWasRecording = confirmedWatchCapture == id || otherID == id
        confirmedWatchCapture = nil
        missingBackupSignal = false
        endBackupActivity(id)
        if interrupted { recordBackupEvent(.interrupted, id: id) }
        #endif
        let hadPeer = peerControl.owesStop(id, other: otherID, requested: requestedPeer)
        peerControl.coordinatedID = nil
        peerPause = PeerPause()
        requestedPeer = false
        confirmed = false
        hasRecordingBytes = false
        recording = nil
        currentID = nil
        endTime = nil
        paused = false
        defer {
            if capture.retainingInput {
                if savedTimer, let following, let ending {
                    completeHandoff(after: id, end: ending, to: following)
                }
                capture.endHandoff()
            }
            resumeRecovery()
            #if os(watchOS)
            if savedTimer, let ending, origin == .local || origin == .elapsedTimer {
                refreshDial(completed: (id, ending))
            } else {
                refreshDial()
            }
            #else
            processNext()
            #endif
            planNext()
        }
        if practice {
            message = "Practice finished. No audio saved."
            #if os(watchOS)
            WKInterfaceDevice.current().play(.stop)
            #endif
            return
        }
        // An interrupted start without a single byte must not cancel the
        // pending reminder or turn this appointment into a completed Stop.
        if failedScheduledStart, let entry {
            do {
                if (try library.byteCountIfPresent(at: audioURL(entry.track)) ?? 0) == 0 {
                    try library.discard(entry.track)
                    try library.clearJournal()
                    peer.send(.state(id, false, terminal: false), live: true)
                    warn(CaptureError.empty)
                    return
                }
            } catch {
                preserveUnverifiedRecording()
                return
            }
        }
        reminders.finished(id)
        if origin == .local && !interrupted && hadPeer {
            sendStop(id)
        }
        // Acknowledgements must survive replay after a crash. A short capture
        // may have no readable file, but its Stop still has to be durable.
        defer { confirmStopped(id) }
        guard var entry else { return }
        // A normally playable opening can still end in an incomplete AAC
        // packet. Recover the intact portion before transfer or transcription.
        if interrupted {
            preserveUnverifiedRecording()
            #if os(watchOS)
            WKInterfaceDevice.current().play(.failure)
            #endif
            return
        }
        do {
            let duration = try Capture.usableDuration(audioURL(entry.track))
            // A delayed finish may only have the first UI tick. The closed
            // file is authoritative when recovering a completed timer.
            entry.track.duration = origin == .elapsedTimer || elapsed <= 0 ? duration : elapsed
            entry.meeting.status = device == .watch ? "Waiting for iPhone" : "Waiting to process"
            #if os(iOS)
            if yieldingToWatch {
                // The Watch may be recording for hours. A normal transfer
                // timeout would submit the short prefix before the file arrives.
                entry.meeting.pendingWork = nil
                entry.meeting.status = "iPhone segment saved. Waiting for Watch audio."
            } else {
                entry.meeting.pendingWork = .transcribe(nil)
                entry.meeting.allowWatchTransfer(confirmed: watchWasRecording, duration: duration, now: Date())
            }
            #endif
            guard commit({ updated in
                updated.insert(entry.track, in: entry.meeting)
                updated.finished.insert(id)
                #if os(iOS)
                updated.noteBackup(.phoneSaved, for: id)
                if yieldingToWatch { updated.noteBackup(.watchResumed, for: id) }
                #endif
                if device == .watch { updated.pending.insert(entry.track.id) }
            }) else { blocked = true; return }
            try library.clearJournal()
            savedTimer = true
            #if os(watchOS)
            WKInterfaceDevice.current().play(.stop)
            retryTransfers()
            #else
            checkAudioSignal(id)
            // The file may have beaten the Watch's live status message.
            // In that order the receiver held the queue for this recorder.
            if !yieldingToWatch || meetings.contains(where: {
                $0.id == id && $0.tracks.contains(where: { $0.mic == .watch })
            }) { queue(id) }
            #endif
        } catch {
            preserveUnverifiedRecording()
            #if os(watchOS)
            WKInterfaceDevice.current().play(.failure)
            #endif
        }
    }

    func extend() {
        guard let id = currentID, let endTime else { return }
        let later = endTime.addingTimeInterval(900)
        guard applyExtension(id, until: later) else { return }
        if peerControl.owesStop(id, other: otherID, requested: requestedPeer) &&
            !peer.send(.extend(id, later), live: true) {
            message = "Extended here only. Check the other device."
        }
    }

    @discardableResult func applyExtension(_ id: UUID, until later: Date) -> Bool {
        guard !WatchIntentWindow.isLocalFixture(id) else { return false }

        guard id == currentID, let end = endTime, end > Date(), later > end, later.timeIntervalSince(end) <= 901 else { return false }
        #if os(iOS)
        let currentIsCalendar = presets.contains { $0.id == id && $0.usesCalendarStart }
        if presets.contains(where: { plan in
            plan.id != id && !plan.cancelled && !index.deleted.contains(plan.id) &&
            !index.finished.contains(plan.id) && (currentIsCalendar || plan.usesCalendarStart) &&
            plan.includesRecorder(.phone) && plan.start < later && plan.end > end
        }) {
            message = "The next iPhone recording needs the microphone. This meeting will stop at its scheduled time."
            return false
        }
        if shortcutTimer == id && !PhoneBackupActivity.shared.allowsExtension(id: id, until: later) {
            message = "The extension would exceed the Live Activity limit. Recording will stop at the current end time."
            return false
        }
        #endif
        do {
            if !paused { try capture.resume(until: later) }
            endTime = later
            restartClock()
            #if os(iOS)
            updateBackupActivity()
            #elseif os(watchOS)
            refreshDial()
            #endif
            if confirmed { updateEndReminder(id, end: later) }
            return true
        } catch { warn(error); return false }
    }

    func warn(_ error: Error) {
        message = error.localizedDescription
        #if os(watchOS)
        WKInterfaceDevice.current().play(.failure)
        #endif
    }
}
