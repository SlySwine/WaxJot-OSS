import SwiftUI

struct WaxJotWatchView: View {
    @Environment(\.waxAccent) private var accent
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var store: RecorderStore
    @State private var confirmMicrophone = false
    @State private var reminderAccess: Reminders.WatchAccess?
    @State private var checkingAlert = false
    @State private var alertResult: Reminders.AlertTest?
    @State private var cancelling: Preset?
    @State private var discarding: Meeting?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 12) {
                    recorder.id("recorder")
                    if let message = store.message, !message.isEmpty {
                        Text(message)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 3)
                    }
                    if store.currentID == nil {
                        if !store.recoveryQueue.isEmpty {
                            RecoveryNotice()
                        }
                        practiceSetting
                        schedule
                        Text("\(RecordingBudget.current(at: store.library.folder).formatted) free · ~32 MB/hour")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if store.pendingCount > 0 {
                        transfers
                    }
                    if store.currentID == nil {
                        pendingMeetings
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .onChange(of: store.currentID) {
                cancelling = nil
                discarding = nil
                confirmMicrophone = false
                scroll.scrollTo("recorder", anchor: .top)
            }
            .onChange(of: store.armedPreset?.revision) {
                if store.armedPreset != nil {
                    scroll.scrollTo("recorder", anchor: .top)
                }
            }
            .onChange(of: store.pendingCount) {
                if let selected = discarding, !store.meetings.contains(where: { $0.id == selected.id }) {
                    discarding = nil
                }
            }
        }
        .onChange(of: phase) { _, next in
            if next == .active { alertResult = nil }
        }
        .onReceive(store.reminders.$watchAccess) { reminderAccess = $0 }
        .alert("Enable recording?", isPresented: $confirmMicrophone) {
            Button("Enable") {
                guard !store.busy, store.currentID == nil else { return }
                store.message = nil
                store.enableRecording()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Record uses your microphone. Scheduled meetings can start after you lower your wrist. Get everyone’s permission first.")
        }
        .confirmationDialog("Discard Watch audio?", isPresented: Binding(
            get: { discarding != nil }, set: { if !$0 { discarding = nil } }
        ), titleVisibility: .visible, presenting: discarding) { meeting in
            Button("Discard Watch copy", role: .destructive) {
                store.discardWatchCopy(meeting.id)
            }
        } message: { meeting in
            Text("This may be the only copy of “\(meeting.title)”. A transfer in progress may still reach your iPhone. To delete an iPhone copy, use the iPhone app.")
        }
        .alert("Cancel scheduled recording?", isPresented: Binding(
            get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }
        ), presenting: cancelling) { preset in
            Button("Cancel recording", role: .destructive) {
                guard !store.busy, store.currentID == nil, preset.end > Date(),
                      store.presets.contains(where: { $0.id == preset.id && $0.revision == preset.revision && !$0.cancelled })
                else { return }
                store.cancel(preset)
            }
            Button("Keep", role: .cancel) {}
        } message: { preset in
            if preset.includesRecorder(.phone) {
                Text("“\(preset.title)” at \(preset.start, style: .time). The iPhone may still start until it receives the cancellation.")
            } else {
                Text("“\(preset.title)” at \(preset.start, style: .time)")
            }
        }
    }

    private var recorder: some View {
        VStack(spacing: 7) {
            HStack(spacing: 5) {
                WaxMark(size: 17)
                Text("WaxJot").font(.headline)
                Spacer()
                if store.charge.warned, store.currentID != nil, !store.paused, !store.practice {
                    Label("Low", systemImage: "battery.25percent")
                        .labelStyle(.titleAndIcon)
                        .symbolRenderingMode(.monochrome)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                        .accessibilityLabel("Low Watch battery")
                }
            }
            .padding(.leading, 8)
            .accessibilityElement(children: .combine)
            if store.currentID != nil {
                activeControls
            } else {
                if store.confirmedPhoneBackup == nil { idleControls }
                if let status = store.microphoneStatus.peerLabel {
                    Text(store.stoppingPeer ? "Waiting for iPhone to stop" : status)
                        .font(.footnote)
                    Button("Stop on iPhone", action: store.stop)
                        .disabled(store.busy)
                }
            }
        }
    }

    private var idleControls: some View {
        let prepared = store.armedPreset != nil
        return VStack(spacing: 6) {
            if store.practice {
                Label("Practice · Mic off", systemImage: "mic.slash.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
            } else {
                scheduledStart
            }
            Button {
                guard !store.busy, store.currentID == nil else { return }
                store.start()
            } label: {
                VStack(spacing: 4) {
                    Circle()
                        .fill(Color.waxDisc)
                        .frame(width: prepared ? 52 : 87, height: prepared ? 52 : 87)
                        .overlay {
                            if store.busy {
                                ProgressView().tint(.white)
                            } else {
                                WaxJotWave().fill(accent)
                                    .frame(width: prepared ? 27 : 40, height: prepared ? 26 : 38)
                            }
                        }
                        .overlay {
                            if store.practice {
                                Circle().strokeBorder(accent,
                                    style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                            }
                        }
                    Text(store.practice ? "Try recording" : (prepared ? "Record separately" : "Record"))
                        .font(prepared ? .footnote : .headline)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.busy)
            .accessibilityLabel(store.practice ? "Start practice" : (prepared ? "Record separately" : "Record"))
            .accessibilityHint(store.practice ? "Rehearse without using the microphone" :
                (prepared ? "The scheduled start may be missed." : "Starts a Watch recording"))
        }
    }

    private var watchPresets: [Preset] {
        store.presets.filter {
            !$0.cancelled && $0.target.includes(.watch) && !store.index.finished.contains($0.id) &&
            !store.index.deleted.contains($0.id) && !store.suppressedStarts.contains($0.id) &&
            !store.index.pendingStops.contains($0.id) &&
            (!$0.usesPhoneBackup || (!store.peerControl.isClosed($0.id) && store.otherID != $0.id))
        }.sorted { $0.start < $1.start }
    }

    /// Readiness confirms the timer only. The active controls wait for written audio.
    @ViewBuilder private var scheduledStart: some View {
        let now = Date()
        let upcoming = watchPresets.filter { $0.end > now }
        if !upcoming.isEmpty {
            let changes = upcoming.flatMap { [$0.watchStandbyStart, $0.start, $0.end] }.filter { $0 > now }.sorted()
            TimelineView(.explicit([now] + changes)) { clock in
                if let preset = upcoming.first(where: { $0.end > clock.date && $0.watchStandbyStart.timeIntervalSince(clock.date) <= 0 }) {
                    VStack(spacing: 4) {
                        if preset.start.timeIntervalSince(clock.date) <= 0 {
                            Text("Start unconfirmed").font(.footnote.weight(.semibold))
                            Button("Record meeting") {
                                guard store.currentID == nil, !store.busy, preset.end > Date() else { return }
                                store.start(preset: preset)
                            }
                            .tint(accent)
                            .accessibilityHint("Records until \(preset.end, style: .time)")
                        } else if let ready = store.armedPreset, ready.id == preset.id, ready.revision == preset.revision {
                            Label("Ready for \(preset.start, style: .time)", systemImage: "timer")
                                .font(.headline)
                                .foregroundStyle(accent)
                            Text("You can lower your wrist.").font(.footnote)
                            Button("Cancel start") { cancelling = preset }
                                .accessibilityHint("Cancel the scheduled recording")
                        } else {
                            Text("Standby unconfirmed").font(.footnote.weight(.semibold))
                            Text("Keep WaxJot open until Ready or the start.").font(.footnote)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(store.busy)
                }
            }
        }
    }

    private var activeControls: some View {
        VStack(spacing: 4) {
            Text(store.practice ? (store.paused ? "Practice paused" : "Practice · Mic off")
                                : (store.paused ? "Watch paused" : (store.confirmed ? "Recording" : "Starting…")))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(accent)
            Text(WaxJotDial.timer(store.elapsed))
                .font(.system(size: 33, weight: .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .accessibilityLabel("Elapsed time")
                .accessibilityValue(Text(Duration.seconds(store.elapsed).formatted(.units(
                    allowed: [.hours, .minutes, .seconds], width: .wide))))
            HStack(spacing: 18) {
                Button(action: store.togglePause) {
                    VStack(spacing: 3) {
                        Image(systemName: store.paused ? "play.fill" : "pause.fill")
                            .font(.title3)
                            .frame(width: 55, height: 55)
                            .background(Color.waxDisc, in: Circle())
                        Text(store.paused ? "Resume" : "Pause").font(.footnote)
                    }
                }
                Button(action: store.stop) {
                    VStack(spacing: 3) {
                        let color = accent
                        Circle()
                            .fill(Color.waxDisc)
                            .strokeBorder(color, lineWidth: 2)
                            .frame(width: 55, height: 55)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(color).frame(width: 19, height: 19)
                            }
                        Text("Stop").font(.footnote.weight(.semibold))
                    }
                }
                .accessibilityLabel(store.practice ? "End practice" : "Stop recording")
            }
            .buttonStyle(.plain)
            .disabled(store.busy)
            if !store.practice, let other = store.microphoneStatus.peerLabel {
                Text(other).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            if let end = store.endTime {
                Text("Ends \(end, style: .time)")
                    .foregroundStyle(.secondary).font(.footnote)
                Button("Extend 15 min", action: store.extend)
                    .tint(accent)
                    .disabled(store.busy)
            }
        }
    }

    private var practiceSetting: some View {
        VStack(spacing: 4) {
            Toggle("Practice", isOn: Binding(
                get: { store.practice },
                set: { practice in
                    if practice {
                        store.message = nil
                        store.practice = true
                        store.refreshDial()
                    } else {
                        confirmMicrophone = true
                    }
                }
            ))
            .disabled(store.busy)
            .tint(accent)
            if store.practice {
                Text("Try the controls without saving audio. Turn Practice off to record.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            reminderSettings
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.waxDisc, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var reminderSettings: some View {
        switch reminderAccess {
        case .enabled:
            Label("Reminders on", systemImage: "bell.fill")
                .foregroundStyle(accent)
            if !store.practice {
                Text("Tap Get ready in the Watch alert. If it’s late, open WaxJot before the meeting.")
                    .foregroundStyle(.secondary)
            }
            // Only offer the isolated alert when it cannot coincide with a
            // known recording window. A test never creates a calendar entry.
            if store.armedPreset == nil && store.pendingStart == nil && store.otherID == nil &&
                !watchPresets.contains(where: { $0.end > Date() && $0.start.timeIntervalSinceNow < 60 }) {
                Button("Test alert") {
                    guard !checkingAlert, !store.busy, store.currentID == nil else { return }
                    checkingAlert = true
                    alertResult = nil
                    Task {
                        alertResult = await store.reminders.tryWatchAlert()
                        checkingAlert = false
                    }
                }
                .disabled(checkingAlert || store.busy)
                .accessibilityHint("Sends one reminder in 30 seconds without recording.")
                Text(alertResult?.instructions ?? "One alert in 30 seconds. No recording.")
                    .foregroundStyle(.secondary)
            }
        case .quiet, .disabled:
            Label(reminderAccess == .quiet ? "Alerts quiet" : "Reminders off", systemImage: "bell.slash")
            Text("Allow WaxJot alerts in notification settings. Until then, open WaxJot before each meeting.")
                .foregroundStyle(.secondary)
        case .undetermined, nil:
            Button("Enable reminders", action: store.enableReminders)
                .disabled(store.busy)
                .accessibilityHint("Allow local alerts for scheduled recordings and end times.")
            if !store.practice {
                Text("Get a Watch alert before recording so you can prepare with a tap.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var schedule: some View {
        let now = Date()
        let upcoming = watchPresets.filter { $0.end > now }
        if !upcoming.isEmpty {
            // No idle timeline. An open schedule refreshes only at a saved boundary.
            let boundaries = upcoming.flatMap { [$0.watchStandbyStart, $0.start, $0.end] }.filter { $0 > now }.sorted()
            TimelineView(.explicit([now] + boundaries)) { clock in
                let pending = upcoming.filter { $0.end > clock.date }
                VStack(alignment: .leading, spacing: 7) {
                    if !pending.isEmpty { section("Scheduled") }
                    ForEach(pending) { preset in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(preset.title).font(.headline).lineLimit(2)
                            Text(preset.start.formatted(.dateTime.month().day().hour().minute()))
                                .font(.footnote).foregroundStyle(.secondary)
                            if store.practice {
                                Text("Turn off Practice to record.")
                                    .font(.footnote)
                                if preset.start.timeIntervalSince(clock.date) <= 0 {
                                    Button("Practice") { store.start(preset: preset) }
                                        .tint(accent)
                                }
                            } else if preset.start > clock.date {
                                Group {
                                    if let ready = store.armedPreset, ready.id == preset.id, ready.revision == preset.revision {
                                        Label("Ready. You can lower your wrist.", systemImage: "timer")
                                            .foregroundStyle(accent)
                                    } else if preset.watchStandbyStart > clock.date {
                                        let from = preset.watchStandbyStart.formatted(date: .abbreviated, time: .shortened)
                                        if preset.prepareEarly == true && preset.reserveOnSave != true {
                                            Text("Open WaxJot from \(from) or tap Get ready in the Watch alert.")
                                        } else {
                                            Text("Open WaxJot from \(from) and wait for Ready.")
                                        }
                                    } else if store.armedPreset != nil || store.currentID != nil {
                                        Text("Check again after the earlier recording.")
                                    } else {
                                        Text("Keep WaxJot open until Ready or the recording starts.")
                                    }
                                }
                                    .font(.footnote)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button("Cancel schedule") { cancelling = preset }
                                .font(.footnote)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(Color.waxDisc, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .disabled(store.busy)
            }
        }
    }

    private var transfers: some View {
        VStack(spacing: 5) {
            Text("Waiting for iPhone (\(store.pendingCount))")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Audio clears after verification and iPhone receipt.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Retry transfer", action: store.retryTransfers)
                .disabled(store.busy)
        }
    }

    @ViewBuilder private var pendingMeetings: some View {
        if !store.meetings.isEmpty {
            LazyVStack(alignment: .leading, spacing: 8) {
                section("Transferring")
                ForEach(store.meetings.sorted { $0.started > $1.started }) { meeting in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(meeting.title).lineLimit(2)
                        Text(meeting.started, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(WaxJotDial.timer(meeting.duration))
                            .font(.footnote).foregroundStyle(.secondary)
                        if !meeting.status.isEmpty {
                            Text(meeting.status).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    Button("Discard Watch copy", role: .destructive) {
                        discarding = meeting
                    }.font(.footnote)
                    .disabled(store.busy || store.currentID != nil)
                    .accessibilityLabel("Discard Watch copy of \(meeting.title)")
                    Divider()
                }
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
