import AVFAudio
import SwiftUI

private extension Preset {
    var preparationWindow: Date {
        preparationStart(on: .phone) ?? preparationStart(on: .watch) ?? start
    }

    // Include the date when the preparation window opens on a different day.
    var preparationTime: String {
        let date = preparationWindow
        guard date != .distantPast else { return "now" }
        return date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,
                              time: .shortened)
    }

    func matches(_ reservation: Preset?) -> Bool {
        reservation?.id == id && reservation?.revision == revision
    }

    var automaticWatchStandby: Bool {
        target.includes(.watch) && prepareEarly == true && reserveOnSave != true
    }

    var recorderChoice: String {
        if usesPhoneBackup { return "Watch with iPhone backup" }
        if usesCalendarStart { return "iPhone at meeting time" }
        return target == .both ? "Watch and iPhone" : target.rawValue
    }

    func interval(showDay: Bool) -> String {
        if !Calendar.current.isDate(start, inSameDayAs: end) {
            return start.formatted(date: .abbreviated, time: .shortened) + " – " +
                end.formatted(date: .abbreviated, time: .shortened)
        }
        let prefix = showDay ? "\(WaxUI.day(start)), " : ""
        return prefix + "\(WaxUI.time(start)) – \(WaxUI.time(end))"
    }
}

struct UpcomingCard: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    let preset: Preset
    var inCalendar = false
    let open: () -> Void

    var body: some View {
        // The Library also shows this card, outside the Schedule timeline.
        // Refresh at standby, the fallback warning, start and end without polling.
        let now = Date()
        let warning = preset.plannedWatchWarning(in: store.reminders.notices)
        let boundaries = Set([preset.preparationWindow, preset.start, preset.end, warning].compactMap { $0 })
        let changes = boundaries.filter { $0 > now }.sorted()
        TimelineView(.explicit([now] + changes)) { clock in
            if preset.end > clock.date {
                card(at: clock.date)
            }
        }
    }

    private func card(at now: Date) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: inCalendar ? microphoneIcon : "calendar")
                            .font(.title2.weight(.medium)).foregroundStyle(accent)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preset.title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        Text("\(preset.interval(showDay: !inCalendar)) · \(preset.recorderChoice)")
                            .font(.subheadline).foregroundStyle(WaxUI.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(WaxUI.muted)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityHidden(true)
                }
                if preset.acknowledged, !preset.matches(store.readyWatch),
                   let prior = store.index.watchPredecessor(for: preset, at: now) {
                    Text("Can follow “\(prior.title)” after \(WaxUI.time(prior.end)). Check that the first timer is Ready.")
                        .font(.subheadline).foregroundStyle(WaxUI.muted)
                } else if inCalendar, !preset.usesPhoneBackup, preset.target == .watch,
                   preset.automaticWatchStandby, preset.watchStandbyStart > now {
                    let time = Calendar.current.isDate(preset.watchStandbyStart, inSameDayAs: preset.start)
                        ? WaxUI.time(preset.watchStandbyStart) : preset.preparationTime
                    Text(preset.acknowledged ? "Watch can prepare from \(time). Tap Get ready if prompted." :
                            "Waiting for Watch to receive schedule")
                        .font(.subheadline).foregroundStyle(WaxUI.muted)
                } else {
                    ActiveScheduleStatus(preset: preset, now: now)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .padding()
            .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private var microphoneIcon: String {
        switch preset.target {
        case .watch: "applewatch"
        case .phone: "iphone"
        case .both: "iphone.and.applewatch"
        }
    }
}

struct WaxSchedule: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.calendar) private var calendar
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var selection: Date?
    @Binding var editing: Preset?

    var body: some View {
        let now = Date()
        let midnight = calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)
        let changes = store.presets.filter { !$0.cancelled }.flatMap { [$0.start, $0.end] }
        let dates = Set(changes + [midnight.addingTimeInterval(-60), midnight]).filter { $0 > now }.sorted()
        TimelineView(.explicit([now] + dates)) { clock in
            let day = selection ?? clock.date
            let grid = ScheduleCalendar(index: store.index, now: clock.date, calendar: calendar)
            VStack(alignment: .leading, spacing: 16) {
                ScheduleMonth(grid: grid, today: clock.date, selection: $selection)
                Divider()
                dayHeader(day, grid: grid)
                pendingCancellations(at: clock.date)
                dayAppointments(day, grid: grid)
                NavigationLink {
                    BackupSetupView()
                } label: {
                    HStack {
                        Label("Backup setup", systemImage: "iphone.and.applewatch")
                        Spacer()
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("calendarBackupSetup")
                .accessibilityHint("Configure Shortcuts and test with the microphone off")
            }
        }
    }

    private func dayHeader(_ date: Date, grid: ScheduleCalendar) -> some View {
        let canAdd = grid.draftInterval(on: date) != nil
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("selectedDay")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            if canAdd {
                Button {
                    let fresh = ScheduleCalendar(index: store.index, now: Date(), calendar: calendar)
                    guard var interval = fresh.draftInterval(on: date) else { return }
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.arguments.contains("-WaxJotLongStandbyPreview") {
                        interval = DateInterval(start: Date().addingTimeInterval(Preset.earlyLead + 3600),
                                                duration: 3600)
                    }
                    #endif
                    editing = Preset(title: "", start: interval.start, end: interval.end,
                                     microphones: store.dualCapture ? .both : .watch, prepareEarly: true,
                                     iPhoneBackup: store.dualCapture ? nil : true)
                } label: {
                    Label("Add", systemImage: "plus").font(.subheadline.bold())
                        .fixedSize()
                        .foregroundStyle(.black)
                        .padding(.horizontal, 15).padding(.vertical, 9)
                        .background(accent, in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Schedule recording")
                .accessibilityHint("New recording for \(date.formatted(date: .long, time: .omitted))")
                .disabled(store.busy)
            } else if calendar.compare(date, to: Date(), toGranularity: .day) != .orderedAscending {
                Text("No time available").font(.subheadline).foregroundStyle(WaxUI.muted)
            }
        }
    }

    @ViewBuilder private func pendingCancellations(at now: Date) -> some View {
        ForEach(store.presets.filter {
            $0.target.includes(.watch) && $0.cancelled && !$0.acknowledged && $0.end > now
        }) { preset in
            Label("Cancelled here. Waiting for the Watch to confirm “\(preset.title)”. Its saved schedule could still start.",
                  systemImage: "exclamationmark.triangle")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func dayAppointments(_ day: Date, grid: ScheduleCalendar) -> some View {
        // On entry, show only what is left today. Selecting the day itself
        // reveals the full day, including earlier appointments.
        let matches = grid.appointments(on: day)
        let visible = selection == nil ? matches.filter { grid.status(of: $0) != .past } : matches
        if visible.isEmpty {
            Text(matches.isEmpty ? "No scheduled recordings" : "No more recordings today")
                .font(.subheadline).foregroundStyle(WaxUI.muted)
        }
        ForEach(visible) { preset in
            if grid.status(of: preset) == .past {
                earlierMeeting(preset)
            } else {
                UpcomingCard(preset: preset, inCalendar: true) { editing = preset }
                if store.index.nextWatchDraft(after: preset, at: Date(), calendar: calendar) != nil {
                    Button {
                        editing = store.index.nextWatchDraft(after: preset, at: Date(), calendar: calendar)
                    } label: {
                        Label("Add next Watch meeting", systemImage: "plus.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.busy)
                    .accessibilityIdentifier("nextWatchMeeting")
                    .accessibilityHint("Opens a Watch-only draft after \(preset.title) with iPhone backup off.")
                }
            }
            if preset.usesPhoneBackup || preset.usesCalendarStart { BackupHistoryView(preset: preset) }
            if preset.usesCalendarStart, grid.status(of: preset) == .active,
               store.currentID == nil, !store.busy {
                Button("Record until \(WaxUI.time(preset.end))") { store.start(preset: preset) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityHint("Start this meeting on the iPhone and stop at the scheduled end")
            }
        }
    }

    private func earlierMeeting(_ preset: Preset) -> some View {
        let saved = store.meetings.first { $0.id == preset.id }
        return VStack(alignment: .leading, spacing: 5) {
            Text(preset.title).font(.headline).foregroundStyle(.white)
            Text("\(preset.interval(showDay: false)) · \(preset.recorderChoice)")
            if store.currentID == preset.id {
                Text(store.phoneRecordingLabel)
            } else if store.otherID == preset.id {
                Text("Check your Watch for the active recording.")
            } else if let saved {
                SavedScheduleStatus(meeting: saved)
            } else if preset.usesCalendarStart {
                Text("No recording saved. Check Recording history for the last step WaxJot reached.")
            } else if preset.usesPhoneBackup {
                Text("No recording in Library yet. Check Recording history below. Watch audio may still arrive.")
            } else if preset.target.includes(.watch) {
                Text("No recording received yet. Watch transfers can finish in the background. Open WaxJot on your Watch and tap Retry transfer if shown.")
            } else {
                Text("No recording saved on iPhone.")
            }
        }
        .font(.subheadline).foregroundStyle(WaxUI.muted)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct SavedScheduleStatus: View {
    @Environment(\.waxAccent) private var accent
    let meeting: Meeting

    var body: some View {
        if meeting.audioRetired || meeting.tracks.isEmpty {
            if meeting.transcript.isEmpty {
                Label("No audio available in Library.", systemImage: "mic.slash")
            } else if meeting.interrupted == true {
                Label("Audio unavailable. The transcript in Library may be incomplete.", systemImage: "exclamationmark.triangle")
            } else {
                Label("Transcript saved in Library. Audio unavailable.", systemImage: "doc.text")
            }
        } else if let warning = meeting.silentTrackLabel {
            Label(warning, systemImage: "mic.slash")
                .foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
        } else if meeting.interrupted == true {
            Label("Recording interrupted. Check the saved portion in Library.", systemImage: "exclamationmark.triangle")
        } else {
            Label("Saved in Library", systemImage: "checkmark.circle")
        }
    }
}

private struct ActiveScheduleStatus: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.waxAccent) private var accent
    let preset: Preset
    let now: Date

    var body: some View {
        let started = preset.start.timeIntervalSince(now) <= 0
        VStack(alignment: .leading, spacing: 5) {
            if preset.usesPhoneBackup {
                backupStatus(started: started)
            } else if preset.target.includes(.watch) {
                if store.otherID == preset.id {
                    Text(store.stoppingPeer ? "Waiting for Watch to stop" : store.microphoneStatus.peerLabel ?? "Check Watch")
                } else if started {
                    Text("Watch start unconfirmed. Open WaxJot on your Watch. If idle, tap Record meeting.")
                        .foregroundStyle(accent)
                } else if preset.matches(store.readyWatch) {
                    Label("Watch ready for timed start", systemImage: "timer")
                        .foregroundStyle(accent)
                } else {
                    Text(preset.acknowledged ? "Schedule saved on Watch" : "Waiting for Watch to receive schedule")
                    if preset.automaticWatchStandby {
                        if preset.watchStandbyStart > now {
                            Text("Watch can prepare from \(preset.preparationTime). Tap Get ready if prompted.")
                        } else if let warning = preset.plannedWatchWarning(in: store.reminders.notices), warning > now {
                            Text("If your Watch alerts you, tap Get ready and wait for Ready.")
                        } else {
                            Text("Standby unconfirmed. Open WaxJot on your Watch and wait for Ready.")
                                .foregroundStyle(accent)
                        }
                    } else if preset.watchStandbyStart.timeIntervalSince(now) <= 0 {
                        Text("Open WaxJot on your Watch now and wait for Ready.")
                            .foregroundStyle(accent)
                    } else {
                        Text("Tap Get ready in the Watch alert or open WaxJot on your Watch in the last \(Int(Preset.watchLead)) seconds.")
                    }
                }
            }
            if preset.target.includes(.phone) {
                if store.currentID == preset.id {
                    Text(store.phoneRecordingLabel)
                } else if started {
                    Text("iPhone start unconfirmed. Tap to review the meeting.")
                        .foregroundStyle(accent)
                } else if preset.usesCalendarStart && !store.automaticBackupChecks {
                    Text("Automatic checks are off. Tap to review Shortcut setup.")
                        .foregroundStyle(accent)
                } else if preset.matches(store.armedPreset) {
                    Label("iPhone ready for timed start", systemImage: "timer")
                        .foregroundStyle(accent)
                } else if AVAudioApplication.shared.recordPermission != .granted {
                    Text("iPhone microphone access needed. Tap to review.")
                        .foregroundStyle(accent)
                } else if preset.usesCalendarStart {
                    Text("Shortcuts will try at \(WaxUI.time(preset.start)). A locked iPhone may miss the start.")
                } else if preset.prepareEarly == true && preset.preparationWindow > now {
                    Text("Open WaxJot on iPhone from \(preset.preparationTime) and wait for Ready.")
                } else if preset.prepareEarly == true {
                    Text("iPhone isn’t ready. Keep WaxJot open until Ready or the recording starts.")
                        .foregroundStyle(accent)
                } else {
                    Text("Keep WaxJot open on iPhone through the start.")
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(WaxUI.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func backupStatus(started: Bool) -> some View {
        if store.currentID == preset.id || store.otherID == preset.id {
            if store.currentID == preset.id { Text(store.phoneRecordingLabel) }
            if store.otherID == preset.id {
                Text(store.stoppingPeer ? "Waiting for Watch to stop" : store.microphoneStatus.peerLabel ?? "Check Watch")
            }
        } else if let saved = store.meetings.first(where: { $0.id == preset.id }) {
            SavedScheduleStatus(meeting: saved)
        } else if store.index.finished.contains(preset.id) {
            Text("Recording stopped. Check Library for audio.")
        } else if started {
            Text(store.watchFailed(preset)
                 ? "Watch couldn’t prepare. Check for an active recording before starting on iPhone."
                 : "Start unconfirmed. Check your Watch before starting manually.")
                .foregroundStyle(accent)
        } else if preset.matches(store.readyWatch) {
            Label("Watch ready for timed start", systemImage: "timer")
                .foregroundStyle(accent)
        } else if preset.matches(store.armedPreset) {
            Label("iPhone backup ready", systemImage: "timer")
                .foregroundStyle(accent)
            Text("Watch reported it couldn’t prepare.")
        } else if store.watchFailed(preset) {
            Text("Watch couldn’t prepare. Keep WaxJot open on iPhone until the backup is ready.")
                .foregroundStyle(accent)
            if AVAudioApplication.shared.recordPermission != .granted {
                Text("Allow the iPhone microphone to use backup.")
            }
        } else {
            if preset.watchStandbyStart > now {
                Text(preset.acknowledged ? "Watch can prepare from \(preset.preparationTime). Tap Get ready if prompted." :
                        "Waiting for Watch to receive schedule")
            } else if let warning = preset.plannedWatchWarning(in: store.reminders.notices), warning > now {
                Text(preset.acknowledged ? "If your Watch alerts you, tap Get ready and wait for Ready." :
                        "Waiting for Watch to receive schedule")
            } else {
                Text("Standby unconfirmed. Open WaxJot on your Watch and wait for Ready.")
                    .foregroundStyle(accent)
                Text("The iPhone mic stays off until the Watch reports a failure.")
            }
            if AVAudioApplication.shared.recordPermission != .granted {
                Text("Allow iPhone microphone access for backup.")
                    .foregroundStyle(accent)
            }
        }
    }
}

struct PresetEditor: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Preset
    @State private var cancelling = false
    @State private var confirmingPhoneTimer = false

    let saved: (Date) -> Void

    init(preset: Preset, saved: @escaping (Date) -> Void) {
        var draft = preset
        // A stale flag on an incompatible booking must not turn on backup
        // when the user later changes microphones or enables preparation.
        if !preset.usesPhoneBackup { draft.iPhoneBackup = nil }
        if !preset.usesCalendarStart { draft.calendarStart = nil }
        _draft = State(initialValue: draft)
        self.saved = saved
    }

    private var existing: Preset? { store.presets.first { $0.id == draft.id } }
    private var isRecording: Bool { store.currentID == draft.id || store.otherID == draft.id }
    private var conflicts: Bool {
        store.overlapsActiveTimer(draft) || store.presets.contains {
            !$0.cancelled && !store.index.finished.contains($0.id) && $0.id != draft.id &&
                $0.start < draft.end && $0.end > draft.start
        }
    }
    private var title: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var phoneAllowed: Bool { AVAudioApplication.shared.recordPermission == .granted }
    private var calendarStartIssue: String? {
        guard draft.usesCalendarStart else { return nil }
        if !store.automaticBackupChecks { return "Turn on automatic checks in Shortcut setup or turn off Start at meeting time." }
        if !phoneAllowed { return "Allow microphone access to use Start at meeting time." }
        if draft.end.timeIntervalSince(draft.start) >= BackupLifetime.limit {
            return "Choose a recording under 8 hours or turn off Start at meeting time."
        }
        return nil
    }

    // A warning opens the same editor as a calendar tap. Reviewing it or
    // changing the global Shortcut preference must not renew the appointment
    // and invalidate the Watch's failure report for the saved revision.
    private var unchanged: Bool {
        guard let plan = existing else { return false }
        return title == plan.title && draft.start == plan.start && draft.end == plan.end &&
            draft.target == plan.target && draft.usesPhoneBackup == plan.usesPhoneBackup &&
            draft.usesCalendarStart == plan.usesCalendarStart &&
            (draft.prepareEarly == true) == (plan.prepareEarly == true) &&
            (draft.reserveOnSave == true) == (plan.reserveOnSave == true)
    }

    // The recorder can hold only the next appointment on this device.
    private func phoneOccupied(at now: Date) -> Bool {
        store.currentID != nil || store.busy || store.presets.contains {
            !$0.cancelled && $0.id != draft.id && $0.includesRecorder(.phone) &&
                (!$0.usesPhoneBackup || store.watchFailed($0)) &&
                !store.index.finished.contains($0.id) && $0.start > now && $0.start < draft.start
        }
    }

    private func canPrepareNow(at now: Date) -> Bool {
        !draft.usesCalendarStart && draft.target.includes(.phone) && draft.prepareEarly == true &&
            draft.preparationWindow.timeIntervalSince(now) <= 0 && draft.start > now &&
            phoneAllowed && !phoneOccupied(at: now)
    }

    private func offersLongStandby(at now: Date) -> Bool {
        !draft.usesCalendarStart && !draft.usesPhoneBackup && draft.prepareEarly == true &&
            draft.start.timeIntervalSince(now) > Preset.earlyLead &&
            draft.end > draft.start && !conflicts && !isRecording
    }

    private func canWarnOnSave(at now: Date) -> Bool {
        var saved = draft
        saved.revision = now
        saved.reserveOnSave = nil
        // A draft has no planner entry until it is saved.
        return saved.automaticWatchStandby &&
            ReminderAlert(preparing: saved, phoneReady: !saved.usesPhoneBackup) != nil
    }

    // Consent for an extended wait belongs to these times and microphones.
    // Clear it at the edit itself, even if the user switches back later.
    private func resettingStandby<Value: Equatable>(_ field: Binding<Value>) -> Binding<Value> {
        Binding(get: { field.wrappedValue }, set: { value in
            guard field.wrappedValue != value else { return }
            field.wrappedValue = value
            if !draft.usesPhoneBackup { draft.iPhoneBackup = nil }
            if !draft.usesCalendarStart { draft.calendarStart = nil }
            draft.reserveOnSave = nil
        })
    }

    @ViewBuilder
    private func preparationControls(at now: Date) -> some View {
        if draft.target == .phone {
            Toggle(isOn: Binding(get: { draft.usesCalendarStart }, set: { enabled in
                guard !enabled || store.automaticBackupChecks else { return }
                if enabled {
                    draft.reserveOnSave = nil
                    draft.prepareEarly = true
                }
                draft.calendarStart = enabled ? true : nil
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Start at meeting time")
                    Text(store.automaticBackupChecks
                         ? "Experimental. Uses Shortcuts. A locked iPhone can miss the recording."
                         : "Enable automatic checks in Shortcut setup first.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!store.automaticBackupChecks && !draft.usesCalendarStart)
            .accessibilityIdentifier("scheduleCalendarStart")
        }
        if !draft.usesCalendarStart {
            let early = Binding(get: { draft.prepareEarly == true }, set: { draft.prepareEarly = $0 })
            let window = Duration.seconds(Preset.earlyLead).formatted(.units(width: .wide))
            Toggle(isOn: resettingStandby(early)) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Prepare early")
                    Text("Normally up to \(window) before start")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("schedulePrepareEarly")
        }

        if draft.target == .watch && draft.prepareEarly == true {
            Toggle(isOn: Binding(get: { draft.usesPhoneBackup }, set: { enabled in
                if enabled {
                    draft.microphones = .watch
                    draft.reserveOnSave = nil
                }
                draft.iPhoneBackup = enabled ? true : nil
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("iPhone backup")
                    Text("Only if the Watch reports it couldn’t prepare. No reply leaves the iPhone mic off.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("schedulePhoneBackup")
        }

        if offersLongStandby(at: now) {
            let wait = Duration.seconds(draft.start.timeIntervalSince(now))
                .formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))
            Toggle(isOn: Binding(get: { draft.reserveOnSave == true }, set: { draft.reserveOnSave = $0 ? true : nil })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Allow standby now")
                    Text("Uses extra power and may hold the mic for \(wait). Long waits are experimental. Calls can interrupt standby.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("scheduleLongStandby")
        }
    }

    @ViewBuilder
    private func phoneTimerChoice(at now: Date) -> some View {
        if existing == nil, draft.usesPhoneBackup, draft.start > now, draft.end > draft.start,
           !conflicts, !phoneOccupied(at: now) {
            let longWait = draft.start.timeIntervalSince(now) > Preset.earlyLead
            Section {
                Button {
                    if longWait { confirmingPhoneTimer = true }
                    else { draft.choosePhoneTimer(at: .now, allowingLongWait: false) }
                } label: {
                    Label("Use iPhone timer", systemImage: "timer")
                }
                .accessibilityIdentifier("choosePhoneTimer")
                .alert("Use extended iPhone standby?", isPresented: $confirmingPhoneTimer) {
                    Button("Use iPhone only") {
                        draft.choosePhoneTimer(at: .now, allowingLongWait: true)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("After you save, the iPhone may hold the mic until \(draft.start.formatted(date: .abbreviated, time: .shortened)). This uses power and can interrupt audio. Keep it charging for long waits. Calls can stop the timer.")
                }
            } header: {
                Text("Away from your Watch?")
            } footer: {
                Text(longWait
                     ? "Choose iPhone only and prepare when you save. Long waits are experimental and use extra power."
                     : "Choose iPhone only and prepare when you save. Wait for Ready, then lock your phone. No Shortcut needed.")
            }
        }
    }

    @ViewBuilder
    private func preparationGuide(at now: Date) -> some View {
        let early = draft.prepareEarly == true
        let later = draft.preparationWindow > now
        let prior = store.index.watchPredecessor(for: draft, at: now)
        VStack(alignment: .leading, spacing: 7) {
            if draft.target.includes(.watch) {
                if !early {
                    Text("Tap Get ready in the Watch alert or open WaxJot on your Watch in the last \(Int(Preset.watchLead)) seconds. Wait for Ready before lowering your wrist.")
                } else if draft.reserveOnSave == true && offersLongStandby(at: now) {
                    Text("After saving, open WaxJot on your Watch and wait for Ready before lowering your wrist.")
                } else if canWarnOnSave(at: now) {
                    if prior == nil && draft.start.timeIntervalSince(now) > Preset.watchAlertLead {
                        Text("If your Watch isn’t ready, look for an alert about \(Int(Preset.watchAlertLead / 60)) minutes before the meeting.")
                    }
                    Text("Tap Get ready on your Watch. Wait for Ready before lowering your wrist.")
                    Text("If your iPhone warns that the Watch isn’t ready, open WaxJot on your Watch and wait for Ready.")
                } else {
                    Text("There may be too little time for an alert. After saving, open WaxJot on your Watch and wait for Ready.")
                }
                Text("Turn off Practice. Allow the Watch microphone and enable reminders on both devices. An offline Watch follows its last saved schedule.")
            }
            if draft.usesPhoneBackup {
                if !phoneAllowed { Text("Allow the iPhone microphone so the backup can work.") }
                if later {
                    Text(store.automaticBackupChecks
                         ? "Shortcuts can check for a Watch failure. Your iPhone may still need to be unlocked."
                         : "Use Backup setup for automatic checks, or open WaxJot on iPhone in the final hour.")
                } else if phoneOccupied(at: now) {
                    Text("The iPhone can prepare one meeting at a time. Check readiness after the earlier recording.")
                }
                Text("If you see iPhone backup ready, skip the Watch alert. If the Watch recovers offline, both devices may record into one meeting.")
                Text("For consecutive Watch timers, turn off iPhone backup for each meeting.")
            } else if draft.usesCalendarStart {
                if let issue = calendarStartIssue {
                    Text(issue).foregroundStyle(.primary)
                }
                Text("A quiet notification asks Shortcuts to record on iPhone only. iOS may ask for approval, delay the start or skip it entirely. For important meetings, use Prepare early and check for Ready.")
                Text("Allow WaxJot notifications for a warning if recording doesn’t start.")
            } else if draft.target.includes(.phone) {
                if draft.target == .phone && early && draft.reserveOnSave != true {
                    Text("For meetings up to an hour apart, choose Prepare early for each iPhone booking. After one timer finishes, WaxJot can try to prepare the next. Standby can keep the microphone in use during the gap.")
                }
                if !phoneAllowed {
                    Text("You can save the schedule. iPhone needs microphone access to prepare and record.")
                }
                if !early {
                    Text("Keep WaxJot open on iPhone through the start. The final minute keeps the screen awake.")
                } else if later {
                    Text("Save now, then open WaxJot on iPhone from \(draft.preparationTime). Wait for Ready before locking.")
                } else if phoneOccupied(at: now) {
                    Text("Another recording has priority. If you get a standby warning, open WaxJot and check for Ready.")
                } else if phoneAllowed {
                    Text("After saving, wait for Ready before locking your iPhone.")
                    if draft.reserveOnSave == true {
                        Text("Keep the iPhone charging for a long wait. Check the timer after calls.")
                    }
                }
            }
            if draft.target.includes(.watch) && !draft.usesPhoneBackup {
                if let prior {
                    Text("Watch only · iPhone backup off")
                        .fontWeight(.medium)
                    Text("If “\(prior.title)” finishes on time, your Watch can try to prepare this timer. The microphone may stay active between meetings. WaxJot saves no audio during the gap.")
                }
                if prior == nil && early && draft.microphones == .watch && draft.reserveOnSave != true {
                    Text("With a gap of 1–60 minutes, your Watch can prepare the next timer. Keep Prepare early on and iPhone backup off for both. No audio is saved between meetings.")
                }
            }
            if !draft.usesCalendarStart && (early || draft.target.includes(.watch)) {
                Text("Preparation uses power, may show the microphone indicator and can interrupt other audio. No audio is saved before the start.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date
                let invalid = draft.start.timeIntervalSince(now) <= 0 || draft.end.timeIntervalSince(draft.start) <= 0 ||
                    title.isEmpty || conflicts || calendarStartIssue != nil
                Form {
                    if let preset = existing, preset.usesPhoneBackup || preset.usesCalendarStart, unchanged {
                        Section("Recording status") {
                            ActiveScheduleStatus(preset: preset, now: now)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityElement(children: .combine)
                        }
                    }
                    Section {
                        TextField("Meeting title", text: $draft.title)
                        DatePicker("Starts", selection: resettingStandby($draft.start))
                            .onChange(of: draft.start) { old, new in
                                draft.end = new.addingTimeInterval(max(60, draft.end.timeIntervalSince(old)))
                            }
                        DatePicker("Ends", selection: resettingStandby($draft.end))
                        #if WAXJOT_TIMING_LAB
                        if existing == nil {
                            Button("Set a 12-second test") {
                                draft.end = draft.start.addingTimeInterval(12)
                                draft.reserveOnSave = nil
                            }
                            .buttonStyle(.borderless)
                        }
                        if draft.end.timeIntervalSince(draft.start) == 12 {
                            Text("Test duration 12 seconds").foregroundStyle(.secondary)
                        }
                        #endif
                    } footer: {
                        if conflicts {
                            Text("Choose a time that doesn’t overlap another recording.")
                        } else if draft.end.timeIntervalSince(draft.start) <= 0 {
                            Text("Choose an end time after the start.")
                        } else if isRecording {
                            Text("Use the recording controls to pause or stop.")
                        } else if draft.start.timeIntervalSince(now) <= 0 {
                            Text("To reschedule, choose a future start time.")
                        } else {
                            Text("Get everyone’s permission before recording. Reminders need notification access and may arrive late or be missed.")
                        }
                    }
                    .disabled(isRecording)
                    Section {
                        let microphones = Binding(
                            get: { draft.target }, set: { draft.microphones = $0 }
                        )
                        Picker("Record on", selection: resettingStandby(microphones)) {
                            ForEach(ScheduledMics.allCases, id: \.self) { mic in
                                Text(mic.rawValue).tag(mic)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("scheduleMicrophones")
                        if !isRecording && draft.start > now {
                            preparationControls(at: now)
                        } else if draft.usesPhoneBackup {
                            LabeledContent("iPhone backup", value: "Watch failure only")
                        }
                        if draft.includesRecorder(.phone) {
                            MicrophoneAccess()
                        }
                        if (draft.usesPhoneBackup || draft.target == .phone) && !isRecording && draft.start > now {
                            NavigationLink {
                                BackupSetupView(forCalendar: draft.target == .phone)
                            } label: {
                                LabeledContent(draft.target == .phone ? "Shortcut setup" : "Backup setup",
                                               value: store.automaticBackupChecks ? "Checks on" : "Optional")
                            }
                            .accessibilityIdentifier("scheduleBackupSetup")
                        }
                    } header: {
                        Text("Microphones")
                    } footer: {
                        if !isRecording && draft.start > now && draft.end > draft.start {
                            preparationGuide(at: now)
                        }
                    }
                    .disabled(isRecording)
                    phoneTimerChoice(at: now)
                    if let preset = existing {
                        if !isRecording && preset.target.includes(.watch) &&
                            (!preset.usesPhoneBackup || !store.watchFailed(preset)) &&
                            preset.start.timeIntervalSince(now) <= 0 && now < preset.end {
                            Text("Open WaxJot on your Watch. If it’s idle, tap Record meeting to record until \(WaxUI.time(preset.end)).")
                        }
                        if !isRecording && preset.includesRecorder(.phone) &&
                            (!preset.usesPhoneBackup || store.watchFailed(preset)) &&
                            preset.start.timeIntervalSince(now) <= 0 && now < preset.end {
                            Button("Record until \(WaxUI.time(preset.end))") {
                                store.start(preset: preset)
                                dismiss()
                            }
                            .disabled(store.currentID != nil || store.busy)
                        }
                        if !isRecording {
                            Button("Cancel scheduled recording", role: .destructive) {
                                cancelling = true
                            }
                            .confirmationDialog("Cancel this recording?", isPresented: $cancelling) {
                                Button("Cancel recording", role: .destructive) {
                                    store.cancel(preset)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                .navigationTitle(existing == nil ? "Schedule recording" : "Scheduled recording")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                    if !isRecording {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(unchanged ? "Done" : (canPrepareNow(at: now) ? "Save & prepare" : "Save")) {
                                if unchanged {
                                    dismiss()
                                    return
                                }
                                let savedAt = Date()
                                guard draft.start > savedAt, calendarStartIssue == nil else { return }
                                if !draft.usesCalendarStart { draft.calendarStart = nil }
                                if !draft.usesPhoneBackup { draft.iPhoneBackup = nil }
                                if !offersLongStandby(at: savedAt) { draft.reserveOnSave = nil }
                                draft.title = title
                                draft.revision = savedAt
                                draft.acknowledged = false
                                if store.savePreset(draft) {
                                    saved(draft.start)
                                    dismiss()
                                }
                            }
                            .accessibilityIdentifier("Save")
                            .disabled(!unchanged && invalid)
                        }
                    }
                }
            }
        }
    }
}

private struct BackupSetupView: View {
    @EnvironmentObject private var store: RecorderStore
    var forCalendar = false

    var body: some View {
        Form {
            Section {
                Toggle("Automatic backup checks", isOn: Binding(
                    get: { store.automaticBackupChecks },
                    set: { store.setAutomaticBackupChecks($0) }
                ))
                .accessibilityIdentifier("automaticBackupChecks")
            } footer: {
                Text("One shortcut supports two choices. Select Start at meeting time on an iPhone booking to try recording when it begins. Watch backup still requires a reported Watch failure.")
                Text("iOS may ask you to approve the shortcut and microphone separately.")
            }

            BackupCheckView()

            Section("1. Allow access") {
                MicrophoneAccess()
                Text("In iPhone Settings, allow notifications and Live Activities for WaxJot.")
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open WaxJot settings", destination: settings)
                }
            }

            Section("2. Set up Shortcuts once") {
                Text("In Shortcuts on iOS 27, tap **New Shortcut**, then **Editor** if shown. Choose **Automation** and scroll to **Apps → Notification**.")
                Text("Tap **App** and select **WaxJot**. Choose **Add Filter → Title contains** and enter this text.")
                Text("WaxJot backup check")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Text("Add **Prepare WaxJot backup** for both types of booking. If it’s already set up, use the same shortcut. Keep **Automation** on and choose **Run Immediately** if offered.")
                Text("Open the shortcut’s **Info → Privacy**. Enable **Allow Running When Locked** if available. Save and use the mic-off test above.")
                if !forCalendar {
                    Text("For Watch backup, you can also use **Time of Day** 10–14 minutes before a regular meeting. The Watch must still report a failure.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let shortcuts = URL(string: "shortcuts://") {
                    Link("Open Shortcuts", destination: shortcuts)
                }
            }

            Section("3. Test a recording") {
                if forCalendar {
                    Text("Turn on Automatic backup checks above. Choose **Record on → iPhone** and **Start at meeting time** for each booking. The microphone stays idle until the start.")
                } else {
                    Text("Turn on Automatic backup checks above. Ready means the backup timer is set. If neither device confirms standby, follow the warning on your iPhone.")
                }
                Text("Schedule a short test with permission, lock your iPhone, then check the sound in Library. The mic-off check only tests whether the shortcut runs.")
                Text("If you can’t find the action, open WaxJot on iPhone and retry the search.")
                Text("For a locked iPhone, standby and recording combined must be under 8 hours. For longer sessions, prepare in WaxJot with your iPhone unlocked.")
            }
        }
        .navigationTitle(forCalendar ? "Shortcut setup" : "Backup setup")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}
