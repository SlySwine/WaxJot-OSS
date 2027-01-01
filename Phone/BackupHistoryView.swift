import SwiftUI

/// History is local and pinned to one saved revision. Never infer a failed
/// recorder from a missing message, even after the meeting has ended.
struct BackupHistoryView: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.waxAccent) private var accent
    let preset: Preset

    private var history: BackupHistory? {
        guard let history = store.index.backupHistory?[preset.id],
              history.revision == preset.revision else { return nil }
        return history
    }

    private var entries: [BackupHistory.Entry] {
        (history?.entries ?? []).filter { !preset.usesCalendarStart || $0.event != .delivered }
    }

    private var hasBackupEvent: Bool {
        let evidence: [BackupHistory.Event] = [.watchFailed, .phoneReady, .phoneRecording, .phoneSaved]
        return entries.contains { evidence.contains($0.event) }
    }

    var body: some View {
        let meeting = store.meetings.first { $0.id == preset.id }
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 3) {
                        if entry.event == .phoneSaved && meeting?.hasSilentPhoneTrack == true {
                            Label("iPhone file saved without sound", systemImage: "mic.slash")
                                .foregroundStyle(accent)
                        } else if entry.event == .watchSaved && meeting?.hasSilentWatchTrack == true {
                            Label("Watch file received without sound", systemImage: "mic.slash")
                                .foregroundStyle(accent)
                        } else if preset.usesCalendarStart && entry.event == .scheduled {
                            Text("iPhone recording scheduled")
                        } else if preset.usesCalendarStart && entry.event == .phoneUnavailable {
                            Text("iPhone could not start recording")
                        } else {
                            Text(entry.summary).foregroundStyle(.primary)
                        }
                        Text(entry.at.formatted(date: .abbreviated, time: .standard))
                            .monospacedDigit().foregroundStyle(WaxUI.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
                if preset.usesCalendarStart {
                    if let at = history?.calendarActionAt {
                        Text("Shortcuts reached WaxJot at \(at.formatted(date: .omitted, time: .standard)).")
                            .foregroundStyle(WaxUI.muted)
                    } else if meeting == nil && preset.end.timeIntervalSinceNow <= 0 &&
                                history?.calendarClaimedAt == nil {
                        Text("No matching start was logged. Check your automation in Shortcuts and try the setup test.")
                            .foregroundStyle(WaxUI.muted)
                    }
                } else if entries.isEmpty {
                    Text("No device updates yet.").foregroundStyle(WaxUI.muted)
                } else if preset.end.timeIntervalSinceNow <= 0,
                          meeting == nil,
                          !hasBackupEvent {
                    Text("No Watch failure appears in this history. The iPhone needs that report to prepare a backup.")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(WaxUI.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
        } label: {
            Label("Recording history", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityLabel("Recording history for \(preset.title)")
        }
        .font(.footnote)
        .tint(accent)
        .padding(.horizontal, 12)
        .accessibilityIdentifier("backupHistory")
    }
}

private extension BackupHistory.Entry {
    var summary: String {
        switch event {
        case .scheduled: "Watch scheduled with iPhone backup"
        case .delivered: "Watch received the schedule"
        case .watchReady: "Watch timer ready"
        case .watchUnavailable: "Watch standby no longer confirmed"
        case .watchFailed:
            switch reason {
            case .microphoneDenied: "Watch microphone permission denied"
            case .interrupted: "Watch standby interrupted"
            case .lowStorage: "Not enough Watch storage"
            case .inputUnavailable: "Watch microphone unavailable"
            case .timerRefused, nil: "Watch could not set the recording timer"
            }
        case .phoneReady: "iPhone backup timer ready"
        case .phoneReleased: "iPhone backup timer cancelled"
        case .phoneUnavailable: "iPhone could not set its timer"
        case .microphoneDenied: "iPhone microphone permission needed"
        case .shortcutUnavailable: "Shortcuts could not start a Live Activity"
        case .phoneRecording: "iPhone recorder started"
        case .watchRecording: "Watch recorder started"
        case .watchResumed: "Watch resumed recording. iPhone backup stopped."
        case .phoneSaved: "iPhone audio saved"
        case .watchSaved: "Watch audio received"
        case .interrupted: "iPhone audio interrupted"
        }
    }
}
