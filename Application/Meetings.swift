import AVFAudio
import Combine
import Foundation
#if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
import UserNotifications

/// Acknowledging the schedule is not acknowledgment from Notification Center.
/// This private test stores only the trial ID, stage times and numeric settings
/// for one short appointment. Nothing in the recorder reads these diagnostics.
enum AlertCheckTrace {
    private static let key = "waxjot.alertCheck49."

    static func select(_ presets: [Preset]) {
        guard let trial = presets.first(where: {
            $0.title == "Watch alert check 49" && $0.microphones == .watch &&
            $0.end.timeIntervalSince($0.start) == 12 && !$0.cancelled &&
            (0...540).contains($0.end.timeIntervalSinceNow)
        }) else { return }
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: key + "revision") == nil else { return }
        defaults.set(trial.id.uuidString, forKey: key + "trial")
        defaults.set(trial.revision.timeIntervalSinceReferenceDate, forKey: key + "revision")
    }

    static func matches(_ command: ReminderAlert.Command) -> Bool {
        guard command.action == .prepare, command.watchLocal, !command.legacyWatchID,
              UserDefaults.standard.string(forKey: key + "trial") == command.id.uuidString,
              let revision = UserDefaults.standard.object(forKey: key + "revision") as? Double else { return false }
        return abs(revision - command.revision.timeIntervalSinceReferenceDate) < 0.0001
    }

    static func mark(_ command: ReminderAlert.Command, _ stage: String,
                     code: Int? = nil, deliveredAt: Date? = nil) {
        guard matches(command) else { return }
        let defaults = UserDefaults.standard
        // watchOS reports a delivery date even if the user never noticed the
        // alert. Keep it separate from when we scanned the list or received a tap.
        if stage == "firstSeenDelivered", defaults.object(forKey: key + stage) != nil { return }
        if let deliveredAt { defaults.set(deliveredAt, forKey: key + "deliveryDate") }
        defaults.set(Date(), forKey: key + stage)
        if let code { defaults.set(code, forKey: key + "errorCode") }
        if let fire = command.checkFire { defaults.set(fire, forKey: key + "target") }
    }

    static func settings(_ command: ReminderAlert.Command, _ settings: UNNotificationSettings) {
        guard matches(command) else { return }
        let values = ["authorization": settings.authorizationStatus.rawValue,
                      "alerts": settings.alertSetting.rawValue, "sound": settings.soundSetting.rawValue,
                      "center": settings.notificationCenterSetting.rawValue,
                      "summary": settings.scheduledDeliverySetting.rawValue,
                      "timeSensitive": settings.timeSensitiveSetting.rawValue]
        UserDefaults.standard.set(values, forKey: key + "settings")
    }
}
#endif

extension RecorderStore {
    func configureReminders() {
        #if os(iOS)
        reminders.currentProbeID = { [weak self] in
            guard let self, automaticBackupChecks, let probe = backupProbe,
                  probe.received == nil, probe.blocksRecording(at: .now) else { return nil }
            return probe.notificationID
        }
        #endif
        reminders.onWarning = { [weak self] in self?.message = $0 }
        reminders.onPrepareOpen = { [weak self] id, revision in
            guard let self, !self.blocked, !self.index.deleted.contains(id),
                  !self.index.finished.contains(id), !self.suppressedStarts.contains(id),
                  let plan = self.presets.first(where: {
                      $0.id == id && $0.revision == revision && !$0.cancelled && $0.end > Date()
                  }) else { return }
            #if os(iOS)
            // A foreground banner tap may have no scene transition. Retry
            // only an eligible timer, never a manual or live capture.
            if self.active, self.currentID == nil, self.armedPreset == nil,
               (plan.target == .phone && plan.mayPrepare(on: .phone, at: .now, in: self.index)) ||
               (plan.phoneBackupMayRetry(at: .now, in: self.index) && self.watchFailed(plan)) {
                self.planNext()
            }
            self.preparationLink = plan
            #else
            // A tap that launches the app is handled by setActive. A banner
            // tapped while already visible may not cause a scene transition.
            // Only retry the exact next booking, never preempt a live timer.
            let now = Date()
            guard self.active, !self.practice, self.currentID == nil, self.pendingStart == nil,
                  self.armedPreset == nil, self.nextTimedAppointment(at: now) == plan,
                  plan.watchMayPrepare(at: now, in: self.index) else { return }
            self.planNext()
            #endif
        }
        reminders.onStart = { [weak self] id in
            guard let self, let p = self.presets.first(where: { $0.id == id }),
                  self.currentID == nil, !self.practice else { return }
            self.start(preset: p)
        }
        reminders.onExtend = { [weak self] id in
            guard self?.currentID == id else { return }
            self?.extend()
        }
        reconcileReminders()
    }

    func reconcileReminders() {
        #if WAXJOT_TIMING_LAB && !WAXJOT_DELAY_LAB
        AlertCheckTrace.select(presets)
        #endif
        var local = index.scheduled(for: device)
        local.finished.formUnion(suppressedStarts)
        #if os(iOS)
        var failures: [UUID: Date] = [:]
        var dates: [UUID: Date] = [:]
        let now = Date()
        var captured = Set<UUID>()
        if confirmed, let currentID,
           local.presets.contains(where: { $0.id == currentID && $0.usesCalendarStart }) {
            captured.insert(currentID)
        }
        for plan in local.presets where plan.usesPhoneBackup && plan.end > now {
            if index.backupHistory?[plan.id]?.hasWatchAudio == true || otherID == plan.id ||
                meetings.contains(where: { $0.id == plan.id }) {
                captured.insert(plan.id)
            } else if watchFailed(plan), let failure = index.watchFailure(for: plan, at: now) {
                failures[plan.id] = plan.revision
                if index.backupHistory?[plan.id]?.canClaim == true { dates[plan.id] = failure.at }
            }
        }
        // A peer file or actual audio retires start protection. A timer
        // alone only retires the earlier preparation warning.
        local.presets.removeAll { captured.contains($0.id) }
        reminders.reconcile(local, active: active, enabled: !practice && !blocked,
                            watchSchedules: presets.filter { !captured.contains($0.id) },
                            readyWatch: readyWatch, confirmedWatch: otherID, readyPhone: armedPreset,
                            automaticBackupChecks: automaticBackupChecks, approvedFailures: failures,
                            failureDates: dates)
        #else
        // A receipt from the phone can close a backup while the Watch sleeps.
        // Its previous notification must not invite a duplicate recording.
        local.finished.formUnion(index.pendingStops)
        local.presets.removeAll { $0.usesPhoneBackup && peerControl.isClosed($0.id) }
        reminders.reconcile(local, active: active, enabled: !practice && !blocked,
                            readyWatch: preparationTimeIsCurrent ? armedPreset : nil,
                            confirmedWatch: currentID, readyPhone: confirmedPhoneBackup)
        #endif
    }

    func enableReminders() {
        reminders.requestPermission()
    }

    private func clearInhibition(_ id: UUID) {
        suppressedStarts.remove(id)
        #if os(iOS)
        unsavedWatchRecoveries[id] = nil
        #endif
    }

    private func inhibitStart(_ id: UUID, recovery: Date? = nil) {
        #if os(iOS)
        // A failed cancellation always takes precedence over a recovery.
        if !suppressedStarts.contains(id) || unsavedWatchRecoveries[id] != nil {
            unsavedWatchRecoveries[id] = recovery
        }
        #endif
        suppressedStarts.insert(id)
        if pendingStart == id { pendingStart = nil }
        if armedPreset?.id == id { disarmRecorder() }
        if currentID == id && !practice { finish(interrupted: false, origin: .peer) }
        reminders.cancel(id)
        planNext()
    }

    func overlapsActiveTimer(_ preset: Preset) -> Bool {
        guard let currentID, currentID != preset.id, let endTime,
              preset.includesRecorder(device), preset.start < endTime else { return false }
        return preset.usesCalendarStart || presets.contains { $0.id == currentID && $0.usesCalendarStart }
    }

    @discardableResult
    func savePreset(_ preset: Preset) -> Bool {
        guard currentID != preset.id, pendingStart != preset.id, otherID != preset.id else {
            message = "This meeting has already started. Stop it before scheduling another."
            return false
        }
        guard preset.start > Date(), preset.end > preset.start, !preset.cancelled,
              !index.finished.contains(preset.id), !index.deleted.contains(preset.id),
              !presets.contains(where: { $0.id == preset.id && $0.cancelled }) else {
            message = "Choose a valid time in the future."
            return false
        }
        guard !overlapsActiveTimer(preset) else {
            message = "Choose a time after the current recording ends."
            return false
        }
        let (value, cancelled) = index.scheduleEdit(preset)
        guard commit({ updated in
            if let cancelled { _ = updated.merge(cancelled) }
            _ = updated.merge(value)
        }) else { return false }
        clearInhibition(preset.id)
        updatePreparedTitle(value)
        if let cancelled {
            reminders.cancel(cancelled.id)
            peer.send(.preset(cancelled))
        }
        #if os(iOS)
        if readyWatch?.id == preset.id { readyWatch = nil }
        if let backupProbe, backupProbe.blocksRecording(at: .now), !index.allowsBackupProbe(at: .now) {
            abortBackupProbe(backupProbe)
        }
        #endif
        if value.includesRecorder(device) { reminders.schedule(value) }
        else {
            reminders.cancel(value.id)
            #if os(iOS)
            reminders.requestPermission()
            #endif
        }
        _ = peer.send(.preset(value))
        planNext()
        return true
    }

    func cancel(_ preset: Preset) {
        guard currentID != preset.id else { return }
        guard var value = presets.first(where: { $0.id == preset.id }) else { return }
        value.revision = index.nextRevision(for: value.id)
        value.cancelled = true
        value.acknowledged = false
        guard commit({ _ = $0.merge(value) }) else {
            inhibitStart(value.id)
            peer.send(.preset(value))
            message = "Timer stopped here, but cancellation couldn’t be saved. Retry before closing WaxJot and check the other device."
            return
        }
        clearInhibition(value.id)
        reminders.cancel(value.id)
        _ = peer.send(.preset(value))
        planNext()
        if value.target == .both || value.usesPhoneBackup || !value.target.includes(device) {
            message = "Cancelled here. The other device may still use its saved time until it confirms."
        } else if !blocked {
            message = "Scheduled recording cancelled."
        }
    }

    private func nextTimedAppointment(at now: Date) -> Preset? {
        presets.filter { plan in
            guard !WatchIntentWindow.isLocalFixture(plan.id) else { return false }
            #if os(watchOS)
            guard !index.pendingStops.contains(plan.id),
                  !plan.usesPhoneBackup || (otherID != plan.id && !peerControl.isClosed(plan.id))
            else { return false }
            #endif
            return !plan.cancelled && plan.start > now &&
                index.permitsRecorder(for: plan, on: device, at: now) &&
                !suppressedStarts.contains(plan.id) && !index.deleted.contains(plan.id) && !index.finished.contains(plan.id)
        }.min { $0.start < $1.start }
    }

    /// No idle polling. A near-term appointment can be handed to the
    /// native recorder before the scene goes inactive. A saved schedule alone
    /// is never evidence of audio. Keep the fallback alert until bytes arrive.
    func planNext(tryImmediately: Bool = true) {
        scheduleTimer?.cancel()
        #if os(watchOS)
        defer { requestPreparationWake() }
        #endif
        #if os(iOS)
        standby = nil
        #endif
        reconcileReminders()
        if let ready = armedPreset, !preparationTimeIsCurrent {
            disarmRecorder()
            if !blocked { message = "Clock changed. Check readiness for “\(ready.title)”." }
        }
        if let ready = armedPreset {
            if practice || blocked || index.finished.contains(ready.id) || index.deleted.contains(ready.id) ||
                (ready.start > Date() && !index.permitsRecorder(for: ready, on: device, at: .now)) ||
                !presets.contains(where: { $0.id == ready.id && $0.revision == ready.revision && !$0.cancelled }) {
                disarmRecorder()
            } else if ready.start.timeIntervalSinceNow <= 0 {
                promotePrepared()
                return
            } else if !presets.contains(where: {
                $0.start > Date() && $0.start < ready.start && !$0.cancelled &&
                index.permitsRecorder(for: $0, on: device, at: .now) &&
                !suppressedStarts.contains($0.id) && !index.deleted.contains($0.id) && !index.finished.contains($0.id)
            }) {
                return
            } else {
                #if os(watchOS)
                watchRefresh.releaseForPreemption(ready)
                #endif
                disarmRecorder()
            }
        }
        // A background delivery can acknowledge a schedule. It cannot verify
        // foreground audio admission, even if record(atTime:) returns true.
        guard active, !practice, !blocked, currentID == nil else { return }
        let now = Date()
        #if os(iOS)
        // A previous recorder may have closed a fraction of a second after
        // the next meeting started. Apply the same one-shot rule as Shortcuts.
        if !preparingBackup, let due = index.dueCalendarStart(at: now),
           startCalendarRecording(due, fromShortcut: false) { return }
        #endif
        #if os(watchOS) && WAXJOT_FOREGROUND_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        if scheduleVisibleTrial(at: now) { return }
        #elseif os(watchOS) && WAXJOT_RECOVERY_TRIAL && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT && WAXJOT_DELAY_LAB
        if scheduleTrialRecovery(at: now) { return }
        #endif
        guard let next = nextTimedAppointment(at: now) else { return }
        let preparation = next.preparationStart(on: device)
        if tryImmediately, let preparation, preparation.timeIntervalSinceNow <= 0, prepareRecorder(next) { return }
        scheduleTimer = Task { @MainActor [weak self] in
            do {
                // One foreground retry near the start if a longer reservation
                // was refused. Never poll the microphone while the app sleeps.
                if let preparation {
                    let retry = next.start.addingTimeInterval(-Preset.watchLead)
                    var attempts = preparation < retry ? [preparation, retry] : [preparation]
                    #if os(watchOS)
                    // A notification can activate the scene before the audio
                    // session becomes available. Allow one settling attempt,
                    // cancelled on inactivity, schedule edit or interruption.
                    if tryImmediately, self?.watchRefresh.hasAttempted(next) == true,
                       preparation.timeIntervalSince(now) <= 0,
                       next.start.timeIntervalSince(now) > 3 {
                        let settle = now.addingTimeInterval(1.5)
                        if retry.timeIntervalSince(now) <= 0 || retry.timeIntervalSince(settle) > 1 {
                            attempts.insert(settle, at: 0)
                        }
                    }
                    #endif
                    for attempt in attempts where attempt > now {
                        while attempt > Date() {
                            try await Task.sleep(for: .seconds(min(86_400, max(0.01, attempt.timeIntervalSinceNow))))
                        }
                        guard !Task.isCancelled, self?.active == true else { return }
                        if self?.prepareRecorder(next) == true { return }
                    }
                }
                #if os(iOS)
                while next.standbyStart > Date() {
                    try await Task.sleep(for: .seconds(min(86400, max(0.01, next.standbyStart.timeIntervalSinceNow))))
                }
                if !Task.isCancelled, self?.active == true, next.showCountdown(at: Date(), device: .phone) {
                    self?.standby = next
                }
                #endif
                while next.start > Date() {
                    try await Task.sleep(for: .seconds(min(86400, max(0.01, next.start.timeIntervalSinceNow))))
                }
            } catch { return }
            guard let self, self.active, !Task.isCancelled else { return }
            #if os(iOS)
            self.standby = nil
            #endif
            guard Admission.canStart(next, at: Date(), index: self.index, automatic: true, device: self.device) else {
                self.planNext()
                return
            }
            #if os(iOS)
            if next.usesCalendarStart {
                if !self.startCalendarRecording(next, fromShortcut: false) { self.planNext(tryImmediately: false) }
                return
            }
            #endif
            self.begin(preset: next, interactive: false)
        }
    }

    func configurePeer() {
        #if os(watchOS)
        peer.repairForReceipt = { [weak self] id in
            guard let self, self.index.pending.contains(id),
                  let meeting = self.meetings.first(where: { $0.tracks.contains { $0.id == id } }),
                  let track = meeting.tracks.first(where: { $0.id == id && $0.originalID != nil }) else { return nil }
            return (meeting.id, track, self.audioURL(track))
        }
        peer.onPreferences = { [weak self] accent, dual in
            self?.chooseAccent(accent)
            self?.dualCapture = dual
        }
        peer.onStandbyOpportunity = { [weak self] in self?.prepareOnDelivery(matching: $0) }
        #endif
        peer.onFailure = { [weak self] in self?.message = $0 }
        peer.onEvent = { [weak self] in self?.receive($0) }
        peer.eventCommitted = { [weak self] event in
            guard let self, !self.blocked else { return false }
            switch event {
            case .stop(let id):
                return self.index.finished.contains(id) || self.index.deleted.contains(id)
            case .state(let id, false, _, _):
                return !self.index.pendingStops.contains(id)
            case .receipt(let id):
                return !self.index.pending.contains(id)
            case .remove(let id):
                return self.device != .watch || self.index.deleted.contains(id)
            case .preset(let p):
                return self.index.deleted.contains(p.id) ||
                    (self.device == .watch && self.index.finished.contains(p.id)) ||
                    (self.index.revision(for: p.id).map { $0.timeIntervalSince(p.revision) >= 0 } ?? false)
            case let .accepted(id, revision):
                return !self.presets.contains { $0.id == id && $0.revision == revision && !$0.acknowledged }
            #if os(iOS)
            case let .standbyUpdate(id, _, sent, reason):
                // A failed index write must leave this decision staged.
                // Duplicates and superseded reports are already settled.
                guard self.acceptsStandbyDecision(id, sent: sent, ready: reason == nil, reason: reason)
                else { return true }
                var candidate = self.index
                return !candidate.applyStandbyReport(event, at: .now)
            #endif
            default: return true
            }
        }
        #if os(iOS)
        peer.onReceivingChanged = { [weak self] _ in
            self?.objectWillChange.send()
            self?.processNext()
        }
        peer.onDiscardedFile = { [weak self] id, track in self?.acknowledgeRetired(id, track: track) }
        #endif
        peer.onFile = { [weak self] in self?.receive(meeting: $0, track: $1, audio: $2) }
        peer.onReady = { [weak self] in
            guard let self, !self.blocked else { return }
            #if os(iOS)
            self.expireAudio()
            self.flushPeerRemovals()
            self.peer.syncPreferences(self.accent, dual: self.dualCapture)
            // Readiness is live and is lost when the phone process exits.
            // Recheck the nearest in-window booking on reconnect, even if the
            // schedule itself was acknowledged. Do not queue stale queries.
            let now = Date()
            if let next = self.presets.filter({
                $0.acknowledged && $0.watchMayPrepare(at: now, in: self.index) &&
                    !self.suppressedStarts.contains($0.id)
            }).min(by: { $0.start < $1.start }) {
                self.peer.send(.preset(next), live: true)
            }
            #else
            self.refreshWatchStandbyReports()
            #endif
            for id in self.index.pendingStops { self.sendStop(id, notify: false) }
            for p in self.presets where !p.acknowledged && p.end > Date() && !self.suppressedStarts.contains(p.id) {
                self.peer.send(.preset(p), live: true)
            }
            #if os(watchOS)
            if self.settleElapsedCaptureOnReconnect() {
                self.retryTransfers()
                return
            }
            #endif
            if let id = self.currentID, !self.practice, self.confirmed {
                self.peer.send(.state(id, true, Date()), live: true)
                self.peer.send(.pauseState(id, self.paused), live: true)
            }
            self.retryTransfers()
        }
    }

    func sendStop(_ id: UUID, notify: Bool = true) {
        if !index.pendingStops.contains(id), !commit({ $0.requestStop(id) }) {
            message = "Stop couldn’t be saved for retry. Check \(peerName)."
        }
        peer.send(.stop(id), live: true)
        peer.send(.stop(id))
        if notify {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.index.pendingStops.contains(id) else { return }
                self.message = "Stop is waiting for confirmation. Check \(self.peerName)."
            }
        }
    }

    func confirmStopped(_ id: UUID) {
        guard currentID != id || practice, pendingStart != id else { return }
        guard index.finished.contains(id) || index.deleted.contains(id) ||
            commit({ $0.finished.insert(id) }) else { return }
        let stopped = PeerEvent.state(id, false, terminal: true)
        peer.send(stopped, live: true)
        peer.send(stopped)
    }

    #if os(iOS)
    private func acceptsStandbyDecision(_ id: UUID, sent: Date, ready: Bool, reason: WatchStandbyFailure?) -> Bool {
        if let pending = unsavedWatchRecoveries[id] {
            // A generic status must never lift a pending withdrawal.
            if ready { return sent.timeIntervalSince(pending) >= 0 }
            guard reason != nil, sent > pending else { return false }
        } else if suppressedStarts.contains(id) {
            // A failed cancellation can still withdraw the old refusal, but
            // an ignored refusal must not become an instruction on relaunch.
            return ready && index.backupHistory?[id]?.failure != nil
        }
        return !peerControl.isClosed(id) && otherID != id
    }

    private func saveStandbyReport(_ event: PeerEvent, for id: UUID, sent: Date, recovery: Bool) -> Bool {
        var updated = index
        guard updated.applyStandbyReport(event, at: .now) else { return false }
        guard commit({ $0 = updated }) else {
            // A recovery stops the old timer even before the write can be retried.
            if recovery { inhibitStart(id, recovery: sent) }
            return false
        }
        if unsavedWatchRecoveries[id] != nil { clearInhibition(id) }
        return true
    }
    #endif

    func receive(_ event: PeerEvent) {
        guard !blocked else { return }
        if let ready = armedPreset, ready.start.timeIntervalSinceNow <= 0,
           !event.revokesStandby(ready) { promotePrepared() }
        switch event {
        case let .standbyUpdate(id, revision, sent, reason):
            #if os(iOS)
            guard let current = presets.first(where: { $0.id == id && $0.revision == revision && $0.usesPhoneBackup }),
                  current.watchMayPrepare(at: .now, in: index) else { return }
            if -sent.timeIntervalSinceNow <= 10 {
                receive(.prepared(id, revision, reason == nil, sent, failure: reason))
            } else {
                // Long delivery delay. A recovery withdraws an old handoff.
                // Ask the Watch for fresh status. Silence grants nothing.
                if acceptsStandbyDecision(id, sent: sent, ready: reason == nil, reason: reason),
                   saveStandbyReport(event, for: id, sent: sent, recovery: reason == nil) {
                    planNext()
                }
                if index.backupHistory?[id]?.lastReport.map({ $0 > sent }) != true {
                    peer.send(.preset(current), live: true)
                }
            }
            #endif
        case let .prepared(id, revision, ready, sent, reason):
            #if os(iOS)
            guard (-3...10).contains(-sent.timeIntervalSinceNow),
                  let current = presets.first(where: { $0.id == id && $0.revision == revision }),
                  current.watchMayPrepare(at: .now, in: index) else { return }
            let confirmsTimer: Bool
            if current.usesPhoneBackup {
                guard acceptsStandbyDecision(id, sent: sent, ready: ready, reason: reason) else { return }
                // The durable history decides ordering. An out-of-order
                // recovery can withdraw backup without proving readiness.
                let latest = index.backupHistory?[id]?.lastReport.map { sent > $0 } ?? true
                guard saveStandbyReport(event, for: id, sent: sent, recovery: ready) else { return }
                confirmsTimer = ready && latest && !suppressedStarts.contains(id)
            } else {
                guard lastReadiness[id].map({ $0.revision != revision || sent > $0.sent }) ?? true else { return }
                lastReadiness[id] = (revision, sent)
                confirmsTimer = ready
            }
            if confirmsTimer { readyWatch = current }
            else if readyWatch?.id == id { readyWatch = nil }
            if current.usesPhoneBackup { planNext() }
            else { reconcileReminders() }
            #endif
        case let .start(id, sent, end, revision):
            let now = Date()
            guard peerControl.claimStart(id, sent: sent, now: now) else { return }
            if currentID == id || pendingStart == id { return }
            guard currentID == nil, !busy, active, !practice,
                  peerControl.acceptsStart(id, sent: sent, end: end, revision: revision,
                                           now: now, index: index, dual: dualCapture) else {
                peer.send(.state(id, false, terminal: false), live: true)
                return
            }
            let preset = presets.first { $0.id == id }
            begin(preset: preset, interactive: false, peerID: id, peerSent: sent)
        case .stop(let id):
            if armedPreset?.id == id { disarmRecorder() }
            peerControl.close(id)
            if currentID == id && !practice {
                finish(interrupted: false, origin: .peer)
            } else {
                if pendingStart == id { pendingStart = nil }
                reminders.finished(id)
                confirmStopped(id)
            }
        case let .pause(id, value, sent, generation):
            guard !practice, !index.finished.contains(id), !index.deleted.contains(id),
                  (-3...5).contains(-sent.timeIntervalSinceNow) else { return }
            // Pause can arrive while the start task is waiting to run or while
            // this device's independent timer is still counting down.
            if value, currentID != id, pendingStart == id || dualCapture ||
                presets.contains(where: { $0.id == id && ($0.target == .both || $0.usesPhoneBackup) }) {
                if armedPreset?.id == id { disarmRecorder() }
                if pendingStart == id { pendingStart = nil }
                reminders.finished(id)
                confirmStopped(id)
                return
            }
            guard currentID == id,
                  latestPeerPause.map({ sent > $0 }) ?? true else { return }
            latestPeerPause = sent
            if value != paused, value || peerPause.permitsResume(generation, active: active) {
                setPaused(value, local: false)
                if currentID == id && paused == value {
                    peerPause.appliedRemoteChange(paused: value, generation: generation)
                }
            }
            if currentID == id { peer.send(.pauseState(id, paused, response: sent), live: true) }
        case let .pauseState(id, value, sent, response):
            guard otherID == id, peerPause.acceptFeedback(sent: sent, response: response, now: Date()) else { return }
            otherPaused = value
            if currentID == id, response != nil, paused != value {
                message = "\(peerName) is \(value ? "paused" : "still recording"). Check both microphones."
            }
        case let .state(id, recording, sent, terminal):
            if recording {
                if index.pendingStops.contains(id) { sendStop(id, notify: false); return }
                guard !index.deleted.contains(id),
                      peerControl.acceptActive(id, sent: sent, now: Date()) else { return }
                if otherID != id { otherPaused = nil }
                otherID = id
                #if os(iOS)
                if readyWatch?.id == id { readyWatch = nil }
                if currentID == id, !practice { confirmedWatchCapture = id }
                recordBackupEvent(.watchRecording, id: id)
                if currentID == id, presets.contains(where: { $0.id == id && $0.usesPhoneBackup }) {
                    // A late Watch recovery can arrive *after* the phone's
                    // timer fires. Keep any local prefix but never send Stop
                    // to the primary recorder or process two separate jobs.
                    finish(interrupted: false, origin: .yieldingToWatch)
                } else if armedPreset?.id == id && armedPreset?.usesPhoneBackup == true {
                    // Watch audio is conclusive even if saving that fact failed.
                    // Replanning against the old refusal would keep the timer.
                    if index.backupHistory?[id]?.hasWatchAudio == true { planNext() }
                    else { inhibitStart(id) }
                } else { reconcileReminders() }
                #endif
            } else if terminal == false {
                // A refused Start cannot cancel a pending Stop or trump a
                // positive report that arrived sooner via a different path.
                if currentID == id, !practice, otherID != id {
                    requestedPeer = false
                    message = "The \(peerName) microphone is unavailable."
                }
            } else {
                // Older builds sent no terminal flag. Only an explicit final
                // report is conclusive enough to suppress later live state.
                if terminal == true { peerControl.close(id) }
                #if os(iOS)
                if readyWatch?.id == id { readyWatch = nil }
                #endif
                if otherID == id {
                    otherID = nil
                    otherPaused = nil
                    #if os(iOS)
                    processNext()
                    #endif
                }
                if currentID == id, !practice {
                    if requestedPeer { message = "The \(peerName) microphone is unavailable." }
                    requestedPeer = false
                }
                if index.pendingStops.contains(id) {
                    commit { $0.confirmStop(id) }
                }
            }
            #if os(watchOS)
            if (recording || terminal == true), presets.contains(where: { $0.id == id && $0.usesPhoneBackup }) {
                if let held = armedPreset, held.id == id, held.start > Date() {
                    disarmRecorder()
                } else {
                    reconcileReminders()
                }
            }
            #endif
        case .preset(var preset):
            // The 27.3 SDK can emit a weak Date comparison missing on some
            // 27.2 builds. A trap here would replay the event on every launch.
            guard !index.deleted.contains(preset.id) else { return }
            #if os(iOS)
            // The Watch can echo or cancel these choices. Granting or
            // rewriting an automatic iPhone start requires local approval.
            if !preset.cancelled {
                let saved = presets.first { $0.id == preset.id }
                if preset.usesPhoneBackup || preset.usesCalendarStart || saved?.usesCalendarStart == true {
                    guard let saved, saved.revision == preset.revision,
                          saved.usesPhoneBackup == preset.usesPhoneBackup,
                          saved.usesCalendarStart == preset.usesCalendarStart else { return }
                }
            }
            #endif
            if device == .watch && index.finished.contains(preset.id) {
                if preset.cancelled { peer.send(.accepted(preset.id, preset.revision)) }
                return
            }
            preset.acknowledged = true
            if let revision = index.revision(for: preset.id), revision.timeIntervalSince(preset.revision) >= 0 {
                if revision == preset.revision {
                    peer.send(.accepted(preset.id, revision))
                    #if os(watchOS)
                    if preset.watchMayPrepare(at: .now, in: index) {
                        replyWithWatchStandby(preset)
                    }
                    #endif
                }
                return
            }
            if device == .watch && preset.end.timeIntervalSinceNow <= 0 {
                // A missed revision may have moved a still-armed start into
                // the past. Persist its replacement before acknowledging it.
                guard commit({ $0.retireSchedule(preset) }) else {
                    inhibitStart(preset.id)
                    return
                }
                clearInhibition(preset.id)
                reminders.cancel(preset.id)
                if currentID == preset.id && !practice { finish(interrupted: false, origin: .peer) }
                planNext()
                peer.send(.accepted(preset.id, preset.revision))
                return
            }
            let prior = presets.first { $0.id == preset.id }
            let obsolete = preset.cancelled || !preset.target.includes(device) ||
                (prior != nil && (prior?.start != preset.start || prior?.end != preset.end))
            guard commit({ _ = $0.merge(preset) }) else {
                if obsolete || armedPreset?.id == preset.id ||
                    (prior?.prepareEarly == true && preset.prepareEarly != true) ||
                    (prior?.reserveOnSave == true && preset.reserveOnSave != true) {
                    inhibitStart(preset.id)
                }
                return
            }
            clearInhibition(preset.id)
            updatePreparedTitle(preset)
            if obsolete {
                if pendingStart == preset.id { pendingStart = nil }
                if currentID == preset.id && !practice { finish(interrupted: false, origin: .peer) }
            }
            if preset.cancelled {
                reminders.cancel(preset.id)
            } else if !index.finished.contains(preset.id) {
                if !practice && preset.target.includes(device) { reminders.prime(preset) }
                else { reminders.cancel(preset.id) }
            }
            planNext()
            peer.send(.accepted(preset.id, preset.revision))
        case let .accepted(id, revision):
            guard let i = presets.firstIndex(where: { $0.id == id && $0.revision == revision && !$0.acknowledged }) else { return }
            if presets[i].cancelled, presets[i].target == .both || presets[i].usesPhoneBackup || !presets[i].target.includes(device) {
                message = "Cancellation confirmed on both devices."
            }
            commit {
                $0.presets[i].acknowledged = true
                if $0.presets[i].usesPhoneBackup { $0.noteBackup(.delivered, for: id) }
            }
            #if os(iOS)
            reconcileReminders()
            #endif
        case let .extend(id, end, sent):
            #if os(iOS)
            guard !presets.contains(where: { $0.id == id && $0.usesCalendarStart }) else { return }
            #endif
            guard !practice, paused || capture.writing,
                  sent.map({ (-3...8).contains(-$0.timeIntervalSinceNow) }) ?? true else { return }
            if applyExtension(id, until: end) { message = "Extended to \(end.formatted(date: .omitted, time: .shortened))." }
        case .receipt(let trackID):
            #if os(watchOS)
            guard index.pending.contains(trackID),
                  let meeting = meetings.first(where: { $0.tracks.contains { $0.id == trackID } }) else { break }
            let timer = armedPreset?.id ?? currentID
            if commit({ idx in
                idx.pending.remove(trackID)
                idx.applyRetention(on: .watch, preservingTimer: timer)
            }) {
                if !meetings.contains(where: { $0.id == meeting.id }) {
                    peer.purgeAudio(for: meeting.id)
                }
                cleanUp()
            }
            #endif
        case .remove(let id):
            #if os(watchOS)
            if armedPreset?.id == id { disarmRecorder() }
            if currentID == id && !practice { finish(interrupted: false, origin: .peer) }
            removeMeeting(id)
            #endif
        }
    }

    #if os(watchOS)
    func discardWatchCopy(_ id: UUID) {
        guard !busy, currentID == nil, let meeting = meetings.first(where: { $0.id == id }),
              meeting.tracks.contains(where: { index.pending.contains($0.id) }) else { return }
        removeMeeting(id)
    }
    #endif

    func retryTransfers() {
        #if os(watchOS)
        for meeting in meetings {
            for track in meeting.tracks where index.pending.contains(track.id) {
                peer.transfer(track, meeting: meeting, url: audioURL(track))
            }
        }
        #endif
    }

    #if os(iOS)
    private func acknowledgeRetired(_ id: UUID, track: UUID) {
        guard !blocked else { return }
        if index.deleted.contains(id) {
            peer.send(.remove(id))
        } else if index.audioRetired(for: id) {
            peer.send(.receipt(track))
        }
    }
    #endif

    func receive(meeting: Meeting, track: RecordingTrack, audio: IncomingAudio) {
        #if os(iOS)
        guard track.mic == .watch, !blocked else { return }
        expireAudio()
        var track = track
        let wasRepaired = track.originalID != nil || meeting.interrupted == true
        // A Watch must never designate a different local file for deletion.
        track.originalID = nil
        // Only a local check of the installed bytes can establish signal.
        track.noSignal = nil
        if index.audioRetired(for: meeting.id) {
            acknowledgeRetired(meeting.id, track: track.id)
            return
        }
        track.duration = audio.duration
        do {
            guard audio.destination == audioURL(track), !index.awaitingDeletion.contains(track.id),
                  try library.readJournal()?.track.id != track.id,
                  try library.byteCountIfPresent(at: library.recoveryURL(track.id)) == nil,
                  !recoveryQueue.contains(where: { $0.track.id == track.id }),
                  !meetings.contains(where: { existing in
                      existing.tracks.contains { saved in
                          saved.originalID == track.id || (saved.id == track.id &&
                              (existing.id != meeting.id || saved.mic != .watch))
                      }
                  }) else { throw CocoaError(.fileWriteFileExists) }
            let previous = meetings.first { $0.id == meeting.id && $0.tracks.contains { $0.id == track.id } }
            // A prior install may have succeeded before its index write
            // failed. Reconcile that duration even for an exact redelivery.
            let priorTrack = previous?.tracks.first { $0.id == track.id }
            let replaced = priorTrack != nil && (!audio.isDuplicate || priorTrack?.duration != audio.duration)
            if let previous, !replaced, !wasRepaired || previous.interrupted == true {
                try audio.install()
                peer.send(.receipt(track.id))
                checkAudioSignal(meeting.id)
                return
            }
            var received = meeting
            if recoveryQueue.contains(where: { $0.meeting.id == meeting.id && $0.meeting.keepAudio == true }) {
                received.keepAudio = true
            }
            received.interrupted = wasRepaired ? true : nil
            received.language = language
            received.pendingWork = .transcribe(nil)
            received.status = "Waiting to process"
            if WatchIntentWindow.isLocalFixture(received.id) {
                received.pendingWork = nil
                received.status = "Local Watch test"
            }

            var held = false
            func save() -> Bool {
                commit { idx in
                    idx.insert(track, in: received)
                    idx.noteBackup(.watchSaved, for: meeting.id)
                    if previous != nil, let m = idx.meetings.firstIndex(where: { $0.id == meeting.id }),
                       let t = idx.meetings[m].tracks.firstIndex(where: { $0.id == track.id }) {
                        idx.meetings[m].tracks[t].duration = audio.duration
                        if replaced {
                            idx.meetings[m].tracks[t].noSignal = nil
                            held = idx.meetings[m].holdChangedSource(track.id)
                        }
                    }
                }
            }
            if previous == nil, let identity = audio.newFileIdentity {
                let copy = AudioPublication(meeting: meeting.id, target: track.id, original: nil, identity: identity)
                try library.publish(copy, index: index, install: audio.install, commit: save)
            } else {
                // The library already owns this track or a verified prefix.
                // A failed index write must never erase that previous file.
                try audio.install()
                let saved = save()
                if held || (!saved && replaced) {
                    processing[meeting.id]?.cancel()
                    backlog.removeAll { $0 == meeting.id }
                }
                guard saved else { return }
            }
            peer.send(.receipt(track.id))
            if otherID == meeting.id { otherID = nil }
            if readyWatch?.id == meeting.id { readyWatch = nil }
            if index.backupHistory?[meeting.id] != nil { planNext() }
            // The Watch may have been away for a month. A newly installed
            // original still expires from its recording date, never receipt.
            expireAudio()
            checkAudioSignal(meeting.id)
            if !held, currentID != meeting.id,
               let row = meetings.first(where: { $0.id == meeting.id }),
               !row.audioRetired, row.transcript.isEmpty {
                queue(meeting.id)
            }
        } catch { message = "Couldn’t verify Watch audio. The Watch keeps its copy. \(error.localizedDescription)" }
        #endif
    }

    @discardableResult func update(_ meeting: Meeting, countingAudio duration: TimeInterval? = nil) -> Bool {
        guard !meeting.sample, let i = meetings.firstIndex(where: { $0.id == meeting.id }) else { return false }
        let original = meetings[i]
        // Processing and editors are not audio owners. A stale callback must
        // never reintroduce retired files or overwrite a newer Keep decision.
        guard original.tracks == meeting.tracks, original.recordedDuration == meeting.recordedDuration,
              !original.audioRetired || meeting.audioRetired else {
            message = "The recording changed. Review it before trying again."
            return false
        }
        let changed = original.transcript != meeting.transcript
        guard commit({ idx in
            idx.meetings[i] = meeting
            #if os(iOS)
            idx.meetings[i].keepAudio = original.keepAudio
            idx.meetings[i].recordTranscriptSource()
            if let duration {
                var tally = AstraUsage.current(idx.astraUsage)
                tally.attempted(duration)
                idx.astraUsage = tally
            }
            #endif
        }) else { return false }
        #if os(iOS)
        if changed { MeetingShortcutBridge.cancel(for: meeting.id) }
        if original.transcript.isEmpty && !meeting.transcript.isEmpty {
            for track in meeting.tracks { WhisperProcessor.clearCheckpoint(for: track.id) }
        }
        #endif
        return true
    }

    func canDeleteMeeting(_ meeting: Meeting) -> Bool {
        !blocked && !meeting.sample && currentID != meeting.id && otherID != meeting.id
    }

    func delete(_ meeting: Meeting) {
        // The Watch can report active recording while confirmation is open.
        // A removal sent to it would stop and erase that live recording.
        guard canDeleteMeeting(meeting) else { return }
        _ = removeMeetings([meeting.id], notifyPeer: true)
    }

    #if os(iOS)
    func selectableMeetingIDs(in rows: [Meeting]) -> Set<UUID> {
        guard !blocked else { return [] }
        var protected = index.pendingStops
        protected.formUnion([currentID, otherID, pendingStart, armedPreset?.id, standby?.id].compactMap { $0 })
        protected.formUnion(recoveryQueue.map(\.meeting.id))
        protected.formUnion(peer.receivingMeetingIDs)
        protected.formUnion(processing.keys)
        protected.formUnion(transcriptionProgress.keys)
        let queued = Set(backlog)
        let now = Date()
        return Set(rows.compactMap { row in
            // When the Watch took over, the short phone opening has no
            // transfer deadline. A Stop receipt alone doesn't release it.
            guard !row.sample, !protected.contains(row.id), !index.deleted.contains(row.id),
                  !row.awaitingWatchFile(at: now), !index.waitingForPrimaryWatch(row) else { return nil }
            // A clip can still say "Waiting to process" while it awaits
            // approval. A pending flag alone does not mean audio is in use.
            if queued.contains(row.id), processingSetup?.permits(row) == true { return nil }
            return row.id
        })
    }

    /// Check the exact rows that were shown for confirmation. A Watch transfer
    /// or processing change while the alert is visible invalidates the batch.
    func deleteSelectedMeetings(_ confirmed: [Meeting]) -> Bool {
        let ids = Set(confirmed.map(\.id))
        guard !ids.isEmpty, ids.count == confirmed.count else { return false }
        let snapshots = Dictionary(uniqueKeysWithValues: confirmed.map { ($0.id, $0) })
        let current = meetings.filter { ids.contains($0.id) }
        guard current.count == ids.count, selectableMeetingIDs(in: current) == ids,
              current.allSatisfy({ $0 == snapshots[$0.id] }) else {
            message = "The selection changed. Review your meetings before deleting."
            return false
        }
        return removeMeetings(ids, notifyPeer: true)
    }
    #endif

    @discardableResult private func removeMeeting(_ id: UUID) -> Bool {
        removeMeetings([id], notifyPeer: false)
    }

    func flushPeerRemovals() {
        let pending = index.pendingPeerRemovals
        guard !pending.isEmpty, !blocked else { return }
        let queued = pending.intersection(index.deleted).filter { peer.send(.remove($0)) }
        if !queued.isEmpty { commit { $0.queuedPeerRemovals(queued) } }
        if queued.count < pending.count {
            message = "Deleted here. WaxJot will retry sending the deletion to your Watch."
        }
    }

    private func removeMeetings(_ ids: Set<UUID>, notifyPeer: Bool) -> Bool {
        let interrupted = recoveryQueue.filter { ids.contains($0.meeting.id) }
        // Persist the full selection and its audio cleanup queue together before
        // canceling work, removing files or asking the Watch to delete anything.
        guard commit({ idx in
            for id in ids { idx.deleteMeeting(id, notifyPeer: notifyPeer) }
            idx.awaitingDeletion.formUnion(interrupted.map(\.track.id))
        }) else { return false }
        #if os(iOS)
        backlog.removeAll { ids.contains($0) }
        for id in ids {
            MeetingShortcutBridge.cancel(for: id)
            processing[id]?.cancel()
            audioSignalChecks[id]?.cancel()
        }
        #endif
        if interrupted.contains(where: { $0.track.id == recoveringID }) { recoveryWork?.cancel() }
        recoveryQueue.removeAll { ids.contains($0.meeting.id) }
        for id in ids { reminders.cancel(id) }
        peer.purgeAudio(for: ids)
        cleanUp()
        if notifyPeer { flushPeerRemovals() }
        return true
    }

    #if os(iOS)
    func setAudioKept(_ keep: Bool, for id: UUID) {
        guard let i = meetings.firstIndex(where: { $0.id == id }),
              !meetings[i].sample, !meetings[i].audioRetired, !meetings[i].tracks.isEmpty else { return }
        if meetings[i].standardAudioExpiry.timeIntervalSinceNow <= 0 {
            if !keep || meetings[i].keepAudio != true { retirePhoneAudio([id], expired: true) }
            return
        }
        commit { $0.meetings[i].keepAudio = keep ? true : nil }
    }

    func discardPendingAudio(_ id: UUID) {
        guard currentID != id, otherID != id,
              let row = meetings.first(where: { $0.id == id }),
              !row.sample, !row.audioRetired, !row.tracks.isEmpty else { return }
        if retirePhoneAudio([id], expired: false) { peer.send(.remove(id)) }
    }

    func cancelAudioExpiry() {
        audioExpiryWake?.cancel()
        audioExpiryWake = nil
        nextAudioExpiry = nil
    }

    /// One wake for the nearest due recording. No timer while inactive and
    /// no extra work per recording tick. The next launch handles missed dates.
    func scheduleAudioExpiry(retryAfter: Date? = nil) {
        guard active, !blocked else { return }
        var deadlines = index.audioDeadlines(recovering: recoveryQueue)
        if let currentID { deadlines[currentID] = nil }
        guard let first = deadlines.values.min() else { cancelAudioExpiry(); return }
        let deadline = max(first, retryAfter ?? first)
        guard nextAudioExpiry != deadline else { return }
        cancelAudioExpiry()
        nextAudioExpiry = deadline
        let delay = min(31 * 86_400, max(0.01, deadline.timeIntervalSinceNow))
        audioExpiryWake = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.active, self.nextAudioExpiry == deadline else { return }
            self.audioExpiryWake = nil
            self.nextAudioExpiry = nil
            self.expireAudio()
        }
    }

    func expireAudio() {
        guard !blocked else { return }
        let now = Date()
        let deadlines = index.audioDeadlines(recovering: recoveryQueue)
        let due = Set(deadlines.compactMap { id, date in
            date.timeIntervalSince(now) <= 0 && id != currentID ? id : nil
        })
        if !due.isEmpty, !retirePhoneAudio(due, expired: true) {
            scheduleAudioExpiry(retryAfter: now.addingTimeInterval(60))
        } else {
            scheduleAudioExpiry()
        }
    }

    @discardableResult
    private func retirePhoneAudio(_ ids: Set<UUID>, expired: Bool) -> Bool {
        guard !ids.isEmpty, currentID.map({ !ids.contains($0) }) ?? true else { return false }
        let interrupted = recoveryQueue.filter { ids.contains($0.meeting.id) }
        guard commit({ $0.retireAudio(for: ids, recovering: interrupted, expired: expired) }) else { return false }
        for id in ids { audioSignalChecks[id]?.cancel() }
        // Text-only work, including a paid in-flight notes request, continues.
        let writing = Set(meetings.filter { ids.contains($0.id) && $0.workToResume == .notes }.map(\.id))
        let cancel = ids.subtracting(writing)
        for id in cancel { processing[id]?.cancel() }
        backlog.removeAll { cancel.contains($0) }
        if interrupted.contains(where: { $0.track.id == recoveringID }) { recoveryWork?.cancel() }
        failedRecovery.subtract(interrupted.map(\.track.id))
        recoveryQueue.removeAll { ids.contains($0.meeting.id) }
        peer.purgeAudio(for: ids)
        cleanUp()
        return true
    }

    /// Only files already queued for deletion block this meeting. Retained
    /// playable audio is never included in a text request.
    func requireAudioCleanup(for id: UUID) throws {
        guard peer.finishInboxCleanup(for: id) else { throw AudioCleanupPending() }
        guard !index.pendingAudioRemoval(for: id).isEmpty else { return }
        cleanUp(for: id)
        guard index.pendingAudioRemoval(for: id).isEmpty else { throw AudioCleanupPending() }
    }
    #endif

    func cleanUp(for meeting: UUID? = nil) {
        let entries = meeting.map { index.pendingAudioRemoval(for: $0) } ?? index.awaitingDeletion
        var removed = Set<UUID>()
        for id in entries {
            do {
                try library.removeRetiredAudio(id)
                #if os(iOS)
                guard WhisperProcessor.clearCheckpoint(for: id) else { throw AudioCleanupPending() }
                #endif
                removed.insert(id)
            } catch { message = AudioCleanupPending().localizedDescription }
        }
        if !removed.isEmpty { commit { $0.finishRemoval(of: removed) } }
    }
}
