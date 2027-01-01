import SwiftUI

enum WaxUI {
    static let ink = Color(red: 0.027, green: 0.027, blue: 0.034)
    static let panel = Color(red: 0.114, green: 0.114, blue: 0.129)
    static let muted = Color(red: 0.74, green: 0.74, blue: 0.765)

    static func clock(_ interval: TimeInterval) -> String {
        let time = Int(max(0, interval.rounded(.down)))
        if time >= 3600 {
            return String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60)
        }
        return String(format: "%02d:%02d", time / 60, time % 60)
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.month().day().year())
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

private struct LibraryDestination: Hashable {
    let id: UUID
    var quote: UUID? = nil
}

private struct LibraryQuery: Equatable {
    let text: String
    let revision: UInt64
}

struct WaxJotPhoneView: View {
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var store: RecorderStore
    @State private var path: [LibraryDestination] = []
    @State private var selecting = false
    @State private var checked = Set<UUID>()
    @State private var deletion: [Meeting]?
    @State private var scheduling = false
    @State private var scheduleDay: Date?
    @State private var settings = false
    @State private var setup = false
    @State private var query = ""
    @State private var results: (request: LibraryQuery, hits: [UUID: LibraryMatch])?
    @State private var sample = WaxSample.supplier
    @State private var presetToEdit: Preset?
    @FocusState private var searching: Bool

    var body: some View {
        let request = searchRequest
        let hits = request == results?.request ? results?.hits : nil
        let searchingLibrary = request != nil && hits == nil
        let visible = visibleMeetings(request, hits: hits)
        let selectable = selecting ? store.selectableMeetingIDs(in: visible) : Set<UUID>()
        let nextTransfer = selecting ? visible.compactMap(\.watchTransferDeadline)
            .filter { $0 > Date() && $0.timeIntervalSinceNow <= 300 }.min() : nil
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !selecting { header }
                        if scheduling {
                            WaxSchedule(selection: $scheduleDay, editing: $presetToEdit)
                        } else {
                            searchField
                            if !store.recoveryQueue.isEmpty {
                                if selecting {
                                    Label("Interrupted recordings awaiting recovery can’t be selected.", systemImage: "lock")
                                        .font(.subheadline).foregroundStyle(WaxUI.muted)
                                } else {
                                    RecoveryNotice()
                                }
                            }
                            if request == nil, let next = nextPreset {
                                UpcomingCard(preset: next) {
                                    finishSelection()
                                    presetToEdit = next
                                }
                            }
                            if searchingLibrary {
                                ProgressView("Searching meetings").padding(.vertical, 32)
                            } else {
                                history(visible, selectable: selectable, hits: hits)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                }
                .id(scheduling)
                .scrollDismissesKeyboard(.interactively)
                .background(WaxUI.ink.ignoresSafeArea())
                // Keep calendar controls fully outside the dock's hit area.
                if scheduling { dock }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: LibraryDestination.self) { destination in
                MeetingDetail(id: destination.id, sample: $sample, libraryQuote: destination.quote)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if selecting { selectionHeader(selectable) }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    deletionBar(visible, selectable: selectable)
                } else if searching {
                    if store.currentID != nil || store.recordOnWatch {
                        RecordingBar().padding(.horizontal)
                    }
                } else if !scheduling {
                    dock
                }
            }
            .onDisappear { finishSelection() }
        }
        .onChange(of: scheduling) {
            if !scheduling { scheduleDay = nil }
            finishSelection()
        }
        .task(id: request) {
            guard let request else { results = nil; return }
            guard request != results?.request else { return }
            do {
                if request.text != results?.request.text {
                    try await Task.sleep(for: .milliseconds(120))
                }
                guard searchRequest == request else { return }
                let matches = try await LibraryMatch.find(request.text, in: store.meetings)
                try Task.checkCancellation()
                if searchRequest == request { results = (request, matches) }
            } catch {
                // A newer query or library revision owns the visible rows.
            }
        }
        .onChange(of: store.preparationLink, initial: true) { _, plan in
            guard let plan else { return }
            store.preparationLink = nil
            guard plan.end > Date(), !store.index.finished.contains(plan.id),
                  store.presets.contains(where: { $0.id == plan.id && $0.revision == plan.revision && !$0.cancelled })
            else { return }
            // Leave any in-progress edits and recording controls intact.
            guard presetToEdit == nil, !settings, !setup, path.isEmpty else {
                store.message = "Check standby for \(plan.title) in Schedule."
                return
            }
            searching = false
            finishSelection()
            scheduleDay = plan.start
            scheduling = true
        }
        .task(id: nextTransfer) {
            // An unapproved clip has no processing wake. Refresh its lock just
            // once at the transfer deadline, only with selection mode open.
            guard let nextTransfer else { return }
            do { try await Task.sleep(for: .seconds(max(0, nextTransfer.timeIntervalSinceNow))) }
            catch { return }
            if !Task.isCancelled && selecting { store.objectWillChange.send() }
        }
        .onChange(of: scenePhase) { if scenePhase == .background { finishSelection() } }
        .onChange(of: query) { if selecting { checked.removeAll() } }
        // An expiry or processing checkpoint can trigger the same search.
        // While it runs, keep checkmarks but disable selection and deletion.
        // Reconcile even when the finished result really is empty.
        .onChange(of: searchingLibrary ? nil : selectable) { _, updated in
            guard let selectable = updated else { return }
            if !checked.isSubset(of: selectable) {
                checked.formIntersection(selectable)
                deletion = nil
            }
        }
        .onChange(of: store.currentID) { if store.currentID != nil { finishSelection() } }
        .onChange(of: store.otherID) { if store.otherID != nil { finishSelection() } }
        .onChange(of: store.meetings.isEmpty) { if store.meetings.isEmpty { finishSelection() } }
        .alert(deletionTitle, isPresented: Binding(
            get: { deletion != nil },
            set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { rows in
            Button(rows.count == 1 ? "Delete 1 meeting" : "Delete \(rows.count) meetings", role: .destructive) {
                guard selecting, checked == Set(rows.map(\.id)) else { return }
                if store.deleteSelectedMeetings(rows) { finishSelection() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This permanently removes the selected transcripts, notes and audio, including audio marked Keep. The Watch will be asked to delete its copies when connected.")
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let standby = store.armedPreset ?? store.standby, !settings, presetToEdit == nil,
               !store.busy, store.currentID == nil, standby.start > Date(),
               store.armedPreset == nil || store.message == nil {
                StandbyBanner(preset: standby)
            } else if let message = store.message {
                HStack {
                    Text(message).font(.subheadline)
                    Spacer()
                    Button { store.message = nil } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("Dismiss")
                }
                .padding(.leading, 14)
                .padding(.vertical, 3)
                .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 15))
                .padding(.horizontal)
            }
        }
        .sheet(isPresented: $setup) {
            ProcessingSheet()
        }
        .sheet(isPresented: $settings) {
            PhoneSettings {
                settings = false
                path = [LibraryDestination(id: sample.id)]
            }
        }
        .sheet(item: $presetToEdit) { preset in
            PresetEditor(preset: preset) { date in
                if scheduling { scheduleDay = date }
            }
        }
        .tint(accent)
        .preferredColorScheme(.dark)
    }

    private var nextPreset: Preset? {
        store.presets.filter { !$0.cancelled && $0.end > Date() && $0.id != store.currentID && !store.index.finished.contains($0.id) }
            .min { $0.start < $1.start }
    }

    private var header: some View {
        let canSelect = !scheduling && !store.meetings.isEmpty
        let stacked = typeSize > .xLarge
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if !scheduling { WaxMark(size: 42) }
                Text(scheduling ? "Schedule" : "WaxJot").font(.largeTitle.bold())
                Spacer(minLength: 0)
                if canSelect, !stacked { selectButton }
                Button { settings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.title2.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(.white)
                .accessibilityLabel("Settings")
            }
            if canSelect, stacked { selectButton }
        }
    }

    private var selectButton: some View {
        Button {
            searching = false
            selecting = true
        } label: {
            Text("Select")
                .font(.body.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(accent.opacity(0.15), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityHint("Choose meetings to delete")
    }

    private func finishSelection() {
        guard selecting else { return }
        selecting = false
        checked.removeAll()
        deletion = nil
        searching = false
    }

    private func selectionHeader(_ selectable: Set<UUID>) -> some View {
        let all = !selectable.isEmpty && selectable == checked
        let choose = searchRequest == nil ? "Select All" : "Select Results"
        return HStack {
            Button {
                searching = false
                checked = all ? [] : selectable
            } label: {
                Text(all ? "Deselect All" : choose)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(selectable.isEmpty)
            Spacer()
            Button(action: finishSelection) {
                Text("Cancel")
                    .fontWeight(.semibold)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial)
    }

    private var deletionTitle: String {
        let count = deletion?.count ?? 0
        return count == 1 ? "Delete 1 meeting?" : "Delete \(count) meetings?"
    }

    private func deletionBar(_ visible: [Meeting], selectable: Set<UUID>) -> some View {
        VStack(spacing: 12) {
            if store.currentID != nil || store.recordOnWatch { RecordingBar() }
            HStack {
                Text("\(checked.count) selected").font(.headline).monospacedDigit()
                Spacer()
                Button(role: .destructive) {
                    searching = false
                    let rows = visible.filter { checked.contains($0.id) }
                    let eligible = store.selectableMeetingIDs(in: rows)
                    guard !rows.isEmpty, rows.count == checked.count, eligible == checked else {
                        checked.formIntersection(eligible)
                        return
                    }
                    deletion = rows
                } label: {
                    Label("Delete", systemImage: "trash")
                        .font(.body.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .tint(.red)
                .disabled(checked.isEmpty || !checked.isSubset(of: selectable))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.title3)
            TextField("Search meetings", text: $query, prompt: Text(typeSize.isAccessibilitySize ? "Search" : "Search meetings").foregroundStyle(WaxUI.muted))
                .focused($searching)
                .frame(minHeight: 34)
                .accessibilityLabel("Search meetings")
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { searching = false }
            if searching || !query.isEmpty {
                Button {
                    query = ""
                    searching = false
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .foregroundStyle(WaxUI.muted)
        .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 13))
    }

    private var searchRequest: LibraryQuery? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scheduling, !text.isEmpty else { return nil }
        return LibraryQuery(text: text, revision: store.libraryRevision)
    }

    private func visibleMeetings(_ request: LibraryQuery?, hits: [UUID: LibraryMatch]?) -> [Meeting] {
        guard !scheduling else { return [] }
        guard request != nil else { return store.meetings }
        // Do not expose stale matches to Select Results or Delete.
        guard let hits else { return [] }
        return store.meetings.filter { hits[$0.id] != nil }
    }

    private func history(_ filtered: [Meeting], selectable: Set<UUID>, hits: [UUID: LibraryMatch]?) -> some View {
        let days = Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.started) }
        return LazyVStack(alignment: .leading, spacing: 0) {
            if days.isEmpty {
                if searchRequest == nil {
                    VStack(spacing: 15) {
                        if !typeSize.isAccessibilitySize { WaxMark(size: 54) }
                        Text("Your meetings").font(.title2.bold())
                        Text(store.processingSetup == nil
                             ? "Get permission before recording. Choose how to turn your recordings into written notes."
                             : "Ask everyone first, then tap Record on iPhone or Watch. The iPhone keeps audio for 30 days unless you choose Keep audio.")
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(WaxUI.muted)
                        if store.processingSetup == nil {
                            Button("Set up transcription") { setup = true }
                                .frame(minHeight: 44).buttonStyle(.borderedProminent)
                                .foregroundStyle(WaxUI.ink)
                        }
                        Button { path.append(LibraryDestination(id: sample.id)) } label: {
                            Text("Explore a sample meeting")
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 54)
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Text(WaxUI.day(day))
                        .font(.title2.bold())
                        .padding(.top, 12)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                    let meetings = (days[day] ?? []).sorted { $0.started > $1.started }
                    ForEach(meetings) { meeting in
                        let match = hits?[meeting.id]
                        if meeting.id != meetings.first?.id { Divider() }
                        if selecting {
                            let available = selectable.contains(meeting.id)
                            Button {
                                searching = false
                                if !checked.insert(meeting.id).inserted { checked.remove(meeting.id) }
                            } label: {
                                row(meeting, match: match, available: available)
                            }
                            .buttonStyle(.plain)
                            .disabled(!available)
                            .accessibilityAddTraits(checked.contains(meeting.id) ? .isSelected : [])
                            .accessibilityHint(available ? "Toggle selection" : "Unavailable for bulk deletion")
                        } else {
                            NavigationLink(value: LibraryDestination(id: meeting.id, quote: match?.quoteID)) {
                                row(meeting, match: match)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(match?.quoteID == nil ? "" : "Opens the matching passage")
                        }
                    }
                    Color.clear.frame(height: 8)
                }
            }
        }
    }

    private func row(_ meeting: Meeting, match: LibraryMatch?, available: Bool = true) -> some View {
        HStack(spacing: 15) {
            if selecting {
                let selected = checked.contains(meeting.id)
                let checkbox = selected ? "checkmark.square.fill" : "square"
                Image(systemName: available ? checkbox : "lock")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(selected ? accent : WaxUI.muted)
                    .frame(width: 46, height: 46)
                    .accessibilityHidden(true)
            } else {
                WaxMark(size: 24).frame(width: 46, height: 46).background(WaxUI.panel, in: Circle())
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.title).font(.headline).lineLimit(2)
                let minutes = Int(meeting.duration / 60)
                let length = minutes > 0 ? "\(minutes) min" : WaxUI.clock(meeting.duration)
                Text("\(WaxUI.time(meeting.started))  ·  \(length)")
                    .font(.subheadline).foregroundStyle(WaxUI.muted)
                if let warning = meeting.silentTrackLabel {
                    Label(warning, systemImage: "mic.slash")
                        .font(.caption.weight(.semibold)).foregroundStyle(accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if meeting.interrupted == true {
                    Label("Recording interrupted", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                }
                if let match, match.source != .title {
                    let term = Text(match.match).foregroundStyle(accent).bold()
                    Text("\(match.before)\(term)\(match.after)")
                        .font(.subheadline)
                        .foregroundStyle(WaxUI.muted)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                        .accessibilityLabel("\(match.source.rawValue). \(match.before)\(match.match)\(match.after)")
                } else if !meeting.status.isEmpty && !(meeting.hasOnlySilentAudio && meeting.transcript.isEmpty) {
                    let status = meeting.status == ProcessingAccessError.missing.localizedDescription
                        ? "Choose transcription in Settings" : meeting.displayedStatus
                    Text(status).font(.caption).foregroundStyle(WaxUI.muted).lineLimit(2)
                } else if !meeting.notes.summary.isEmpty {
                    Text(meeting.notes.summary)
                        .font(.subheadline).foregroundStyle(WaxUI.muted).lineLimit(2)
                }
                if let progress = store.transcriptionProgress[meeting.id], progress < 1 {
                    ProgressView(value: progress).accessibilityLabel("Transcription")
                }
            }
            Spacer(minLength: 4)
            if !selecting { Image(systemName: "chevron.right").foregroundStyle(WaxUI.muted) }
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var dock: some View {
        VStack(spacing: 12) {
            if store.currentID != nil || store.recordOnWatch {
                RecordingBar()
            }
            HStack {
                tab("Library", systemImage: "line.3.horizontal", isSchedule: false)
                if store.currentID == nil && !store.recordOnWatch {
                    Button { store.start() } label: {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 2).frame(width: 49, height: 49)
                            if store.busy {
                                ProgressView()
                            } else {
                                Circle().fill(accent).frame(width: 33, height: 33)
                            }
                        }
                        .frame(width: 68, height: 57)
                    }
                    .disabled(store.busy)
                    .accessibilityLabel("Record on iPhone")
                    .accessibilityIdentifier("record")
                }
                tab("Schedule", systemImage: "calendar", isSchedule: true)
            }
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func tab(_ title: String, systemImage: String, isSchedule: Bool) -> some View {
        Button { scheduling = isSchedule } label: {
            VStack(spacing: 5) {
                Image(systemName: systemImage).font(.title3.weight(isSchedule ? .regular : .black))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Text(title).font(.footnote.weight(scheduling == isSchedule ? .semibold : .regular))
                    .lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
            .foregroundStyle(scheduling == isSchedule ? accent : .white)
        }
        .accessibilityAddTraits(scheduling == isSchedule ? .isSelected : [])
    }
}

private struct PhoneSettings: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    let showSample: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                AccentPicker()
                ProcessingSettings()
                Section {
                    NavigationLink {
                        ShortcutSettings()
                    } label: {
                        Label("ChatGPT shortcut", systemImage: "text.bubble")
                    }
                } footer: {
                    Text("Optional. Share one transcript at a time for an English draft.")
                }
                Section {
                    MicrophoneAccess()
                    Toggle("Record on both devices", isOn: $store.dualCapture)
                        .disabled(store.currentID != nil || store.busy)
                } footer: {
                    Text("For manual recordings, request the other microphone when both apps are active. Schedules use their own microphone choices. Lock state or distance can leave one track.")
                }
                Section {
                    NavigationLink {
                        BackupSettings()
                    } label: {
                        Label("Back up & restore", systemImage: "externaldrive")
                    }
                    LabeledContent("Free on iPhone", value: RecordingBudget.current(at: store.library.folder).formatted)
                    LabeledContent("Recording format", value: "AAC · 64 kbps mono")
                    LabeledContent("Audio on iPhone", value: "30 days")
                } header: {
                    Text("Storage")
                } footer: {
                    Text("The Watch clears its copy after verified transfer. On iPhone, audio expires 30 days after recording. Open a meeting and choose Keep audio to save it indefinitely or More actions → Delete audio to remove it early. Transcripts and notes stay. Allow about 32 MB per hour per microphone.")
                }
                Section {
                    NavigationLink {
                        WaxPrivacyView()
                    } label: {
                        Label("Privacy & data", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("privacyAndData")
                    Button("Explore a sample meeting", action: showSample)
                } footer: {
                    Text("Always get permission from everyone present before recording.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
