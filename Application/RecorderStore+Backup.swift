import Foundation
import AVFAudio
#if os(iOS)
import UserNotifications

extension BackupProbe {
    /// Notification removal can synchronously wait for a system service.
    /// Never hold the main thread while saving a booking or arming its timer.
    func removeNotification() {
        let ids = [notificationID]
        Task.detached(priority: .utility) {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }
}
#endif

extension RecorderStore {
    #if os(watchOS)
    /// A confirmed backup already covers this slot. Do not invite a second
    /// capture from a stale alert. The Watch still has its remote Stop button.
    var confirmedPhoneBackup: Preset? {
        guard !practice, let id = otherID else { return nil }
        return presets.first { $0.id == id && $0.usesPhoneBackup && !$0.cancelled && $0.end > Date() }
    }

    /// Store the outcome locally too. If a live reply cannot be delivered,
    /// a later status request can report the same failure for that revision.
    func reportWatchStandby(_ plan: Preset, ready: Bool, failure: WatchStandbyFailure? = nil) {
        let now = Date()
        let reason = plan.usesPhoneBackup ? failure : nil
        let event = PeerEvent.prepared(plan.id, plan.revision, ready, now, failure: reason)
        if plan.usesPhoneBackup, ready || reason != nil {
            if unsavedWatchFailure?.id == plan.id { unsavedWatchFailure = nil }
            var updated = index
            if updated.applyStandbyReport(event, at: now) {
                if !commit({ $0 = updated }), let reason {
                    unsavedWatchFailure = (plan.id, plan.revision, reason)
                }
            }
            // A live reply can vanish when watchOS ends a short refresh.
            // Queue the same decision with its original timestamp. It has
            // the same revision and deduplication checks at the receiver.
            peer.send(.standbyUpdate(plan.id, plan.revision, now, reason))
        }
        peer.send(event, live: true)
    }

    func replyWithWatchStandby(_ plan: Preset) {
        let held = armedPreset?.id == plan.id && armedPreset?.revision == plan.revision &&
            preparationTimeIsCurrent
        let now = Date()
        let transient = unsavedWatchFailure.flatMap {
            $0.id == plan.id && $0.revision == plan.revision ? $0.reason : nil
        }
        let reason = held || practice || currentID != nil ? nil :
            (transient ?? index.watchFailure(for: plan, at: now)?.reason)
        peer.send(.prepared(plan.id, plan.revision, held, now, failure: reason), live: true)
    }

    /// Reconfirm known refusals with fresh timestamps after reconnect.
    /// Another meeting's reservation must not hide a delegated appointment.
    func refreshWatchStandbyReports() {
        let now = Date()
        var reported = Set<UUID>()
        if let ready = armedPreset, ready.start > now {
            replyWithWatchStandby(ready)
            reported.insert(ready.id)
        }
        let eligible = presets.filter {
            $0.prepareEarly == true && !suppressedStarts.contains($0.id) &&
                $0.watchMayPrepare(at: now, in: index)
        }.sorted { $0.start < $1.start }
        for plan in eligible where !reported.contains(plan.id) {
            if reported.isEmpty || index.watchFailure(for: plan, at: now) != nil ||
                (unsavedWatchFailure?.id == plan.id && unsavedWatchFailure?.revision == plan.revision) {
                replyWithWatchStandby(plan)
                reported.insert(plan.id)
            }
        }
    }
    #else
    var canTestBackup: Bool {
        active && automaticBackupChecks && !preparingBackup && !busy && !blocked &&
        armedPreset == nil && currentID == nil && pendingStart == nil && otherID == nil &&
        backupProbe?.blocksRecording(at: .now) != true && index.allowsBackupProbe(at: .now)
    }

    func beginBackupProbe() -> BackupProbe? {
        guard canTestBackup else { return nil }
        let next = BackupProbe(fire: Date().addingTimeInterval(20))
        backupProbe = next
        return next
    }

    func abortBackupProbe(_ probe: BackupProbe) {
        guard backupProbe?.fire == probe.fire else { return }
        backupProbe = nil
        probe.removeNotification()
    }

    func setAutomaticBackupChecks(_ value: Bool) {
        guard automaticBackupChecks != value else { return }
        UserDefaults.standard.set(value, forKey: "automaticBackupChecks")
        automaticBackupChecks = value
        if !value, let backupProbe { abortBackupProbe(backupProbe) }
        // Turning off automation stops a future Shortcut reservation. It
        // does not silently discard a recording already in progress.
        if !value, let timer = shortcutTimer, armedPreset?.id == timer { disarmRecorder() }
        if value { enableReminders() }
        reconcileReminders()
    }

    func watchFailed(_ plan: Preset) -> Bool {
        guard !blocked, !suppressedStarts.contains(plan.id), !peerControl.isClosed(plan.id),
              otherID != plan.id, readyWatch?.id != plan.id || readyWatch?.revision != plan.revision
        else { return false }
        return index.watchFailure(for: plan, at: .now) != nil
    }

    func recordBackupEvent(_ event: BackupHistory.Event, id: UUID) {
        guard !blocked, presets.contains(where: { $0.id == id && ($0.usesPhoneBackup || $0.usesCalendarStart) && !$0.cancelled }),
              index.backupHistory?[id]?.entries.last?.event != event else { return }
        _ = commit { $0.noteBackup(event, for: id) }
    }

    /// The user must configure an iOS automation. A plain push, app refresh
    /// or WCSession message never enters this system audio-intent path.
    func prepareFromShortcut() async -> String {
        let skipped = "No eligible backup."
        guard automaticBackupChecks, !preparingBackup, !Task.isCancelled else { return skipped }
        if var probe = backupProbe, probe.blocksRecording(at: .now) {
            probe.observeAction(at: .now)
            if probe.received != nil, backupProbe?.received == nil {
                backupProbe = probe
                probe.removeNotification()
            }
            return "Setup check only. Microphone off."
        }
        retryProtectedStartup()
        // A second appointment can arrive while the first timer's completion
        // is queued. Close only a recorder whose own deadline has passed.
        if let armedPreset, armedPreset.end.timeIntervalSinceNow <= 0 { promotePrepared() }
        if currentID != nil, let endTime, endTime.timeIntervalSinceNow <= 0 { finish(interrupted: false) }
        if !blocked, let plan = index.dueCalendarStart(at: .now) {
            if index.backupHistory?[plan.id]?.calendarActionAt == nil {
                _ = commit { $0.noteCalendarAction(for: plan, at: .now) }
            }
            guard !busy, currentID == nil, armedPreset == nil, pendingStart == nil,
                  !practice, !suppressedStarts.contains(plan.id) else { return skipped }
            preparingBackup = true
            defer {
                preparingBackup = false
                reconcileReminders()
            }
            guard AVAudioApplication.shared.recordPermission == .granted else {
                recordBackupEvent(.microphoneDenied, id: plan.id)
                return "Allow microphone access in WaxJot."
            }
            let activity = PhoneBackupActivity.shared
            guard await activity.prepare(plan) else {
                recordBackupEvent(.shortcutUnavailable, id: plan.id)
                return "Live Activity unavailable. Open WaxJot."
            }
            guard !Task.isCancelled, activity.isActive(id: plan.id),
                  startCalendarRecording(plan, fromShortcut: true) else {
                activity.end(id: plan.id)
                return "Scheduled recording did not start."
            }
            // Let the existing watchdog verify bytes, the local route and
            // meter signal during the intent. Never wait for the whole meeting.
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while currentID == plan.id && !confirmed && ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { break }
            }
            if currentID == plan.id && confirmed { return "Recording on iPhone." }
            return "iPhone audio unconfirmed. Check WaxJot."
        }
        guard !blocked, !busy, currentID == nil, pendingStart == nil, armedPreset == nil,
              let plan = index.nextShortcutBackup(at: .now), watchFailed(plan) else { return skipped }
        preparingBackup = true
        defer { preparingBackup = false }
        // In a cold process the stored failure may precede a cancellation,
        // edit or recovery already waiting in WatchConnectivity.
        guard await peer.finishPendingScheduleChanges(), peer.canPrepareAfterDelivery,
              automaticBackupChecks, !Task.isCancelled, watchFailed(plan),
              !busy, currentID == nil, pendingStart == nil, armedPreset == nil,
              index.nextShortcutBackup(at: .now)?.id == plan.id else { return skipped }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            recordBackupEvent(.microphoneDenied, id: plan.id)
            return "Allow microphone access in WaxJot."
        }
        let activity = PhoneBackupActivity.shared
        guard await activity.prepare(plan) else {
            recordBackupEvent(.shortcutUnavailable, id: plan.id)
            return "Live Activity unavailable. Open WaxJot."
        }
        // ActivityKit can yield while another Watch message reaches the
        // delegate. Drain that work as well. A recovery cancels admission,
        // but a late receipt alone must not forfeit this one-shot attempt.
        guard !Task.isCancelled, await peer.finishPendingScheduleChanges(),
              !Task.isCancelled, peer.canPrepareAfterDelivery, watchFailed(plan),
              prepareRecorder(plan, fromShortcut: true) else {
            activity.end(id: plan.id)
            return skipped
        }
        return "iPhone backup ready."
    }

    func updateBackupActivity() {
        guard let id = shortcutTimer, currentID == id, let endTime else { return }
        PhoneBackupActivity.shared.update(id: id, recording: confirmed, paused: paused, end: endTime)
    }

    func endBackupActivity(_ id: UUID) {
        guard shortcutTimer == id else { return }
        shortcutTimer = nil
        PhoneBackupActivity.shared.end(id: id)
    }

    func backupActivityLost(id: UUID) {
        guard shortcutTimer == id else { return }
        if armedPreset?.id == id {
            disarmRecorder(failure: .interrupted)
        } else if currentID == id {
            finish(interrupted: true)
        }
    }
    #endif
}
