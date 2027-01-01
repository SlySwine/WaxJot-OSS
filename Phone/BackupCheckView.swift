import SwiftUI
import UserNotifications

/// A setup check uses the automation's normal title, but never a meeting's
/// notification identifier, category or payload.
struct BackupCheckView: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.scenePhase) private var phase
    @State private var resumed = Date()
    @State private var submitting = false
    @State private var problem: String?
    @State private var deliveredID: String?

    var body: some View {
        let probe = store.backupProbe
        let now = Date()
        let steps = [probe?.fire, probe?.expires].compactMap { $0 }.filter { $0 > now }
        Section {
            TimelineView(.explicit([now] + steps)) { clock in
                let time = max(resumed, clock.date)
                let running = probe?.blocksRecording(at: time) == true
                VStack(alignment: .leading, spacing: 8) {
                    if let problem {
                        Text(problem).foregroundStyle(.secondary)
                    } else if let probe {
                        status(probe, at: time)
                            .accessibilityIdentifier("backupProbeStatus")
                    } else if !store.automaticBackupChecks {
                        Text("Set up Shortcuts below, then turn on automatic backup checks.")
                    } else if !store.canTestBackup {
                        Text("Try again with both devices idle, no reserved timers and no meetings in the next 62 minutes.")
                    } else {
                        Text("After tapping, lock your iPhone. Return here after 80 seconds to see the result.")
                    }
                    if !running {
                        Button(submitting ? "Scheduling…" : "Send test in 20 seconds") {
                            guard !submitting, store.canTestBackup else { return }
                            submitting = true
                            problem = nil
                            Task { await schedule() }
                        }
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                        .disabled(submitting || !store.automaticBackupChecks || !store.canTestBackup)
                        .accessibilityIdentifier("backupProbeTest")
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Label("Test Shortcut", systemImage: "mic.slash")
        } footer: {
            Text("The mic stays off. This only checks whether the Shortcut reaches WaxJot. A locked iPhone may still decline recording.")
        }
        .onChange(of: store.automaticBackupChecks) { problem = nil }
        .onChange(of: phase) {
            if phase == .active { resumed = Date() }
        }
    }

    @ViewBuilder private func status(_ probe: BackupProbe, at now: Date) -> some View {
        if let received = probe.received {
            Label("Shortcut reached WaxJot at \(received.formatted(date: .abbreviated, time: .standard))",
                  systemImage: "checkmark.circle")
            Text("If you tapped Allow, this test needed your help. Verify sound with a short test recording and playback.")
        } else if now < probe.fire {
            Text("Lock your iPhone now. The quiet test is set for \(probe.fire.formatted(date: .omitted, time: .standard)). Return here in about a minute.")
        } else if now < probe.expires {
            Text("Waiting for the Shortcut until \(probe.expires.formatted(date: .omitted, time: .standard)).")
        } else {
            Group {
                if deliveredID == probe.notificationID {
                    Text("The notification arrived. WaxJot got no reply from Shortcuts within a minute. Check the title filter and Allow Running When Locked.")
                } else {
                    Text("No reply within a minute. Check the automation and notification settings, then try again.")
                }
            }
            .task(id: resumed) {
                let notifications = await UNUserNotificationCenter.current().deliveredNotifications()
                guard !Task.isCancelled, store.backupProbe?.fire == probe.fire else { return }
                deliveredID = notifications.first { $0.request.identifier == probe.notificationID }?.request.identifier
            }
        }
    }

    @MainActor private func schedule() async {
        defer { submitting = false }
        let center = UNUserNotificationCenter.current()
        let access = await center.notificationSettings().authorizationStatus
        guard access == .authorized || access == .provisional else {
            problem = "Allow notifications for WaxJot in Settings, then try again."
            return
        }
        // Keep the final notification slot free for a real appointment.
        guard await center.pendingNotificationRequests().count < 63 else {
            problem = "No space for a test notification. Meeting alerts take priority."
            return
        }
        guard phase == .active, !Task.isCancelled, store.automaticBackupChecks,
              let probe = store.beginBackupProbe() else { return }
        let content = UNMutableNotificationContent()
        content.body = "Shortcut test only. Microphone off. Return to Backup setup to see the result."
        let request = BackupCheckNotification.request(id: probe.notificationID, eligibleAt: probe.fire, content: content)
        do {
            try await center.add(request)
            // Turning off checks or saving a nearby booking can cancel the
            // probe while the notification center is accepting the request.
            if store.backupProbe?.fire != probe.fire { probe.removeNotification() }
        } catch {
            store.abortBackupProbe(probe)
            problem = "Couldn’t schedule the test. Check notification settings and try again."
        }
    }
}
