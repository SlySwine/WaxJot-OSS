import SwiftUI

extension Meeting {
    /// Report only confirmed silence. A second file may still need verification.
    var silentTrackLabel: String? {
        let phone = hasSilentPhoneTrack
        let watch = hasSilentWatchTrack
        guard phone || watch else { return nil }
        if hasOnlySilentAudio {
            if phone && watch { return "No sound in either the iPhone or Watch recording" }
            return phone ? "No sound in the iPhone recording" : "No sound in the Watch recording"
        }
        if phone && !watch && tracks.contains(where: { $0.mic == .watch }) {
            return "iPhone recording is silent. Check Watch audio."
        }
        if watch && !phone && tracks.contains(where: { $0.mic == .phone }) {
            return "Watch recording is silent. Check iPhone audio."
        }
        return "Some recordings are silent. Check the other files."
    }

    /// A silent file stays available for playback and retention controls.
    fileprivate var transcriptionTracks: [RecordingTrack] {
        tracks.filter { $0.noSignal != true }
    }

    /// Some earlier versions saved this exact failure in the library.
    /// Keep the record intact and distinguish it from a new generation.
    var displayedStatus: String {
        if !transcript.isEmpty && status == "Transcript saved. The service returned an unexpected response." {
            return "Last notes attempt failed. Your transcript is saved. Retry notes without sending audio again."
        }
        return status
    }
}

struct MeetingDetail: View {
    enum Page: String, CaseIterable, Identifiable {
        case notes = "Notes", transcript = "Transcript", ask = "Ask"
        var id: Self { self }
    }

    @EnvironmentObject private var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focusedQuote: UUID?

    let id: UUID
    @Binding var sample: Meeting
    var libraryQuote: UUID? = nil
    @State private var openedLibraryQuote = false

    @State private var player = PhonePlayback()
    @State private var page = Page.notes
    @State private var returnPage: Page?
    @State private var trackID: UUID?
    @State private var discardingAudio = false
    @State private var undoingKeep = false
    @State private var highlight: UUID?
    @State private var scrollRequest = UUID()
    @State private var find = false
    @State private var searchText = ""
    @State private var selectedHit: UUID?
    @State private var showFollowUp = false
    @State private var showShare = false
    @State private var showTranslations = false
    @State private var question = MeetingQuestion()
    @State private var editor: MeetingDraft?
    @State private var editingTitle = false
    @State private var title = ""
    @State private var confirmingDelete = false
    @State private var confirmingRetry = false
    @State private var notesOnly = false
    @State private var requestedSource: RecordingTrack?
    @State private var requestedSetup: UUID?
    @State private var requestedRetry = AudioRetry.transcribe
    @State private var usePhoneNow = false
    @State private var setupProcessing = false
    @State private var shareApproval: Meeting?
    @State private var showShortcutSetup = false

    private var meeting: Meeting? {
        id == sample.id ? sample : store.meetings.first { $0.id == id }
    }

    private var selectedTrack: RecordingTrack? {
        guard let meeting, !meeting.audioRetired,
              meeting.workToResume == nil || meeting.workToResume == .notes else { return nil }
        if let trackID, let selected = meeting.tracks.first(where: { $0.id == trackID }) { return selected }
        let sources = meeting.transcriptionTracks
        return sources.first { $0.id == meeting.sourceTrackID } ?? sources.first ?? meeting.tracks.first
    }

    private var recording: Bool {
        store.currentID != nil || store.busy || store.recordOnWatch || store.armedPreset != nil
    }

    var body: some View {
        Group {
            if let meeting {
                VStack(spacing: 0) {
                    navigation(meeting)
                    content(meeting)
                }
                .onAppear {
                    guard let libraryQuote, !openedLibraryQuote else { return }
                    openedLibraryQuote = true
                    reveal(libraryQuote, fromLibrary: true)
                }
                .sheet(item: $editor) { initial in
                    MeetingEditor(initial, commit: saveDraft)
                }
                .sheet(isPresented: $find, onDismiss: {
                    guard let selectedHit else { return }
                    self.selectedHit = nil
                    reveal(selectedHit)
                }) {
                    TranscriptFinder(query: $searchText, transcript: meeting.transcript) { selectedHit = $0 }
                }
                .sheet(isPresented: $showShare) {
                    ShareMeeting(meeting: meeting)
                }
                .sheet(isPresented: $showFollowUp) {
                    FollowUpDraft(notes: meeting.notes)
                }
                .sheet(isPresented: $setupProcessing) {
                    ProcessingSheet()
                }
                .sheet(isPresented: $showShortcutSetup) {
                    NavigationStack {
                        ShortcutSettings()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showShortcutSetup = false }
                                }
                            }
                    }
                }
                .confirmationDialog("Draft with ChatGPT?", isPresented: Binding(
                    get: { shareApproval != nil }, set: { if !$0 { shareApproval = nil } }
                ), titleVisibility: .visible, presenting: shareApproval) { approved in
                    Button("Share transcript once") {
                        player.pause()
                        page = .notes
                        store.requestShortcutDraft(for: approved)
                    }
                    Button("Set up the shortcut") { showShortcutSetup = true }
                } message: { approved in
                    Text("Your WaxJot Draft shortcut can read the full transcript and timestamps for “\(approved.title)” once and send them to ChatGPT. No audio or private notes are sent. Check your shortcut and get permission to share. The approval expires in five minutes.")
                }
                .alert("Rename meeting", isPresented: $editingTitle) {
                    TextField("Title", text: $title)
                    Button("Save") {
                        edit {
                            $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                            return true
                        }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel", role: .cancel) {}
                }
                .confirmationDialog("Delete this meeting?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete meeting", role: .destructive) {
                        player.reset()
                        store.delete(meeting)
                        if self.meeting == nil { dismiss() }
                    }.disabled(!store.canDeleteMeeting(meeting))
                } message: {
                    if store.index.waitingForPrimaryWatch(meeting) {
                        Text("The full Watch recording hasn’t arrived. Deleting this meeting removes the transcript, notes and audio, including the Watch recording when it connects.")
                    } else {
                        Text("This removes the transcript, all notes and any saved audio. The Watch will be asked to remove its copy when connected.")
                    }
                }
                .confirmationDialog("Delete all audio for this meeting?", isPresented: $discardingAudio, titleVisibility: .visible) {
                    Button("Delete audio", role: .destructive) {
                        player.reset()
                        store.discardPendingAudio(meeting.id)
                    }
                } message: {
                    Text("This permanently removes every microphone recording and stops any unfinished transcription. Your saved transcript and notes stay. The Watch will be asked to remove its copy when connected.")
                }
                .confirmationDialog("Undo Keep?", isPresented: $undoingKeep, titleVisibility: .visible) {
                    if meeting.standardAudioExpiry.timeIntervalSinceNow <= 0 {
                        Button("Delete audio now", role: .destructive) {
                            player.reset()
                            store.setAudioKept(false, for: meeting.id)
                        }
                    } else {
                        Button("Restore 30-day limit") {
                            if meeting.standardAudioExpiry > Date() {
                                store.setAudioKept(false, for: meeting.id)
                            } else {
                                store.message = "The original deletion date has passed. Review Undo Keep again."
                            }
                        }
                    }
                } message: {
                    Text(meeting.standardAudioExpiry.timeIntervalSinceNow <= 0
                         ? "The 30-day period ended \(meeting.audioDeletionDate). Undoing Keep now removes all recordings permanently. Your saved transcript and notes stay."
                         : "Audio will be deleted \(meeting.audioDeletionDate), 30 days from the recording. Your saved transcript and notes stay.")
                }
                .confirmationDialog(retryQuestion, isPresented: $confirmingRetry, titleVisibility: .visible) {
                    Button(retryAction) {
                        retry()
                    }
                } message: {
                    Text(processingDisclosure(meeting))
                }
            } else {
                ContentUnavailableView("Meeting unavailable", systemImage: "waveform")
            }
        }
        .background(WaxUI.ink.ignoresSafeArea())
        .toolbar(meeting == nil ? .visible : .hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if store.currentID != nil || store.recordOnWatch {
                RecordingBar().padding(.horizontal, 16)
            }
        }
        .onChange(of: selectedTrack, initial: true) { _, _ in
            guard let track = selectedTrack else {
                player.reset()
                return
            }
            player.load(track, meeting: id, store: store)
        }
        .onChange(of: recording) { _, active in
            if active { player.pause(releaseSession: store.currentID == nil && store.armedPreset == nil && !store.busy) }
        }
        .onChange(of: meeting?.transcript) { _, _ in
            question = MeetingQuestion(question: question.question)
        }
        .onDisappear { player.reset() }
    }

    @discardableResult
    private func edit(_ change: (inout Meeting) -> Bool) -> Bool {
        guard var value = meeting, change(&value) else { return false }
        if value.sample {
            sample = value
            return true
        }
        if let previous = meeting { value.protectEdits(since: previous) }
        return store.update(value)
    }

    private func saveDraft(_ draft: MeetingDraft, removing: Bool) -> Bool {
        edit { draft.apply(to: &$0, removing: removing) }
    }

    /// Previewing a different microphone must never replace an in-progress upload.
    /// The menu still offers an explicit, separately confirmed restart.
    private func resumeSource(_ value: Meeting) -> RecordingTrack? {
        guard let setup = store.processingSetup,
              case let .resume(source) = value.audioRetry(setup: setup.id, library: store.library) else { return nil }
        return value.transcriptionTracks.first { $0.id == source }
    }

    private func primarySource(_ value: Meeting) -> RecordingTrack? {
        if let saved = resumeSource(value) { return saved }
        let sources = value.transcriptionTracks
        if sources.count == 1 { return sources.first }
        if value.waitingForWatch { return sources.first { $0.mic == .phone } }
        // Initially the player displays the first track. Only a deliberate
        // selection in the picker opts out of comparing both microphones.
        return sources.first { $0.id == trackID }
    }

    private func primaryLabel(_ value: Meeting) -> String {
        guard let setup = store.processingSetup else { return "Set up transcription" }
        let track = primarySource(value)
        if value.audioRetry(setup: setup.id, using: track?.id, library: store.library) == .startOver {
            return "Start transcription over"
        }
        if let saved = resumeSource(value) { return "Resume \(saved.mic.rawValue) transcription" }
        if value.waitingForWatch && track?.mic == .phone { return "Use iPhone now" }
        if let track { return "Transcribe \(track.mic.rawValue) audio" }
        return "Transcribe automatically"
    }

    private var retryQuestion: String {
        if notesOnly { return "Generate notes?" }
        if usePhoneNow { return "Use iPhone now?" }
        if requestedRetry == .startOver { return "Start transcription over?" }
        guard let track = requestedSource else { return "Choose a microphone automatically?" }
        if requestedRetry == .resume(track.id) { return "Resume \(track.mic.rawValue) transcription?" }
        return "Transcribe the \(track.mic.rawValue) recording?"
    }

    private var retryAction: String {
        if notesOnly { return "Generate notes" }
        if usePhoneNow { return "Use iPhone now" }
        switch requestedRetry {
        case .resume: return "Resume"
        case .startOver: return "Start over"
        case .transcribe: return "Transcribe"
        }
    }

    private func processingDisclosure(_ value: Meeting) -> String {
        guard let setup = store.processingSetup else { return "Choose a service in Settings." }
        var lines = [String]()
        if !notesOnly {
            if usePhoneNow {
                lines.append("Only the iPhone recording will be transcribed. A Watch recording that arrives later won’t be transcribed.")
            } else if requestedSource == nil {
                lines.append("WaxJot will compare the available microphones and choose one recording.")
            }
            if requestedRetry == .startOver {
                if setup.voice == .offline {
                    lines.append("Starting over replaces saved transcription progress.")
                } else if let job = value.remoteJob, let count = job.count, count > 0,
                          job.next == count && !TranscriptValidity.hasSpeech(job.words) {
                    lines.append("The previous attempt returned no usable speech. Retrying sends the recording again and may incur another charge.")
                } else {
                    lines.append("Saved progress can’t be reused. Starting over sends the full recording and may charge you again for earlier sections.")
                }
            }
            if setup.voice != .offline {
                let source = requestedSource.map { "the \($0.mic.rawValue) recording" } ?? "one microphone recording"
                lines.append("Send \(source) through \(setup.origin?.host() ?? "your server") to \(setup.audioDescription). OpenAI API charges apply.")
                let duration = requestedSource?.duration ?? value.transcriptionTracks.map(\.duration).max() ?? 0
                if duration > 0 {
                    let amount = setup.voice.approximateCost(seconds: duration)
                    let estimate = amount.formatted(.currency(code: "USD"))
                    lines.append("The full recording may cost about \(estimate). Actual usage may differ.")
                }
                if setup.automaticAstraHours != nil {
                    lines.append("Manual approval can exceed your automatic audio limit.")
                }
                if setup.voice == .astra { lines.append("OpenAI may retain content in monitoring logs for up to 30 days, with exceptions.") }
                if requestedRetry != .startOver && value.remoteJob?.waitingForReply == true {
                    lines.append("The unfinished section may be billed again.")
                }
            } else { lines.append("Transcribe on this iPhone.") }
            lines.append(value.keepAudio == true
                         ? "Audio stays on this iPhone until you delete it or undo Keep."
                         : "Audio stays on this iPhone until \(value.audioDeletionDate). Choose Keep audio to save it longer.")
        }
        if notesOnly || value.notes == MeetingNotes() {
            if setup.notes == .plan {
                lines.append(setup.account == nil ? "Connect ChatGPT for notes later." :
                    "Only transcript text goes to \(setup.notesModelName) for notes using your ChatGPT plan.")
            } else if setup.notes == .project {
                lines.append("Sending transcript text for notes uses your OpenAI API budget.")
            }
        }
        if notesOnly { lines.append("New notes can replace the summary, decisions, actions and open questions. Your transcript and My notes are kept.") }
        return lines.joined(separator: "\n\n")
    }

    private func requestRetry(using track: RecordingTrack?) {
        guard let setup = store.processingSetup else { setupProcessing = true; return }
        guard let value = meeting, value.transcript.isEmpty, !value.audioRetired else { return }
        let sources = value.transcriptionTracks
        guard !sources.isEmpty, track.map({ sources.contains($0) }) ?? true else { return }
        let saved = resumeSource(value)
        requestedSetup = setup.id
        requestedSource = track ?? saved ?? (sources.count == 1 ? sources.first : nil)
        requestedRetry = value.audioRetry(setup: setup.id, using: requestedSource?.id, library: store.library)
        usePhoneNow = value.waitingForWatch && requestedSource?.mic == .phone && saved == nil
        notesOnly = false
        confirmingRetry = true
    }

    private func requestNotes() {
        guard let setup = store.processingSetup,
              setup.notes != .plan || (setup.account != nil && ChatGPTAccount.shared.activeID == setup.account &&
                                        ChatGPTAccount.shared.supports(model: setup.notesModel, effort: setup.notesEffort))
        else { setupProcessing = true; return }
        requestedSetup = setup.id
        notesOnly = true
        confirmingRetry = true
    }

    private func retry() {
        guard let meeting, !meeting.sample, store.currentID != id else { return }
        guard requestedSetup == store.processingSetup?.id else {
            store.message = "Transcription settings changed. Review the request again."
            return
        }
        if notesOnly {
            if !meeting.transcript.isEmpty { store.retryNotes(meeting) }
        } else if meeting.transcript.isEmpty {
            let sources = meeting.transcriptionTracks
            guard requestedSource.map({ sources.contains($0) }) ?? (sources.count > 1) else {
                store.message = "The recording changed. Choose the microphone again."
                return
            }
            store.retry(meeting, using: requestedSource?.id, confirming: requestedRetry)
        }
    }

    private func navigation(_ meeting: Meeting) -> some View {
        HStack(spacing: 7) {
            Button {
                if let returnPage {
                    page = returnPage
                    player.pause()
                } else {
                    dismiss()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    if let returnPage, !typeSize.isAccessibilitySize {
                        Text(returnPage.rawValue).font(.subheadline)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Back to \(returnPage?.rawValue ?? "library")")
            Spacer()

            if !meeting.transcript.isEmpty {
                Button { find = true } label: {
                    Image(systemName: "magnifyingglass")
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Find in transcript")
            }
            Button { showShare = true } label: {
                Image(systemName: "square.and.arrow.up")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Share meeting text")
            .disabled(MeetingShare.choices(for: meeting).isEmpty)
            Menu {
                Button("Rename", systemImage: "pencil") {
                    title = meeting.title
                    editingTitle = true
                }
                Button("Add action item", systemImage: "checkmark.circle") {
                    editor = MeetingDraft(.task(nil))
                }
                Button("Draft follow-up", systemImage: "envelope") {
                    showFollowUp = true
                }

                if !meeting.sample {
                    if !meeting.transcript.isEmpty {
                        if (meeting.shortcutDraft ?? "").isEmpty {
                            Button("Draft with ChatGPT", systemImage: "text.bubble") {
                                shareApproval = meeting
                            }.disabled(recording)
                        }
                        Button("Regenerate notes", systemImage: "text.badge.checkmark") {
                            requestNotes()
                        }.disabled(!store.canRetry(meeting))
                    }
                    if !meeting.audioRetired, !meeting.tracks.isEmpty {
                        Button("Delete audio", systemImage: "waveform.slash", role: .destructive) {
                            discardingAudio = true
                        }.disabled(store.currentID == id || store.otherID == id)
                    }
                    if !meeting.audioRetired && meeting.transcript.isEmpty && !meeting.hasOnlySilentAudio {
                        let sources = meeting.transcriptionTracks
                        if sources.count > 1 {
                            Menu("Transcribe again", systemImage: "arrow.clockwise") {
                                if resumeSource(meeting) == nil {
                                    Button("Choose automatically") { requestRetry(using: nil) }
                                }
                                ForEach(sources) { source in
                                    Button("\(source.mic.rawValue) · \(WaxUI.clock(source.duration))") {
                                        requestRetry(using: source)
                                    }
                                }
                            }.disabled(!store.canRetry(meeting))
                        } else if let source = sources.first {
                            Button(meeting.waitingForWatch && source.mic == .phone ? "Use iPhone now" : "Transcribe again", systemImage: "arrow.clockwise") {
                                requestRetry(using: source)
                            }.disabled(!store.canRetry(meeting))
                        }
                    }
                    Button("Delete meeting", systemImage: "trash", role: .destructive) {
                        confirmingDelete = true
                    }.disabled(!store.canDeleteMeeting(meeting))
                }
            } label: {
                Image(systemName: "ellipsis")
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("More actions")
        }
        .padding(.horizontal, 9)
        .font(.title3.weight(.semibold))
        .foregroundStyle(.white)
    }

    private func content(_ meeting: Meeting) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    heading(meeting).id(id)
                    if selectedTrack != nil {
                        if meeting.tracks.count > 1 {
                            VStack(alignment: .leading, spacing: 2) {
                                trackSelector(meeting)
                                if let reason = meeting.sourceReason {
                                    Text(reason).font(.caption).foregroundStyle(WaxUI.muted)
                                }
                            }
                        }
                        AudioStrip(playback: player, recording: recording, prepared: store.armedPreset != nil)
                    }
                    if typeSize.isAccessibilitySize {
                        pagePicker.pickerStyle(.menu)
                    } else {
                        pagePicker.pickerStyle(.segmented).controlSize(.large)
                    }
                    if !meeting.status.isEmpty && !(meeting.hasOnlySilentAudio && meeting.transcript.isEmpty) {
                        Text(meeting.displayedStatus).font(.subheadline).foregroundStyle(WaxUI.muted)
                    }
                    if let progress = store.transcriptionProgress[id], progress < 1 {
                        ProgressView(value: progress) {
                            Text(store.processingSetup?.voice.rawValue ?? "Processing").font(.footnote)
                        } currentValueLabel: {
                            Text(progress, format: .percent.precision(.fractionLength(0)))
                        }
                    }
                    if !meeting.sample && (meeting.workToResume == nil || meeting.waitingForWatch) {
                        if meeting.transcript.isEmpty && !meeting.audioRetired && !meeting.transcriptionTracks.isEmpty {
                            Button(primaryLabel(meeting)) {
                                requestRetry(using: primarySource(meeting))
                            }
                            .buttonStyle(.borderedProminent).foregroundStyle(WaxUI.ink)
                            .disabled(!store.canRetry(meeting))
                        } else if !meeting.transcript.isEmpty && meeting.notes == MeetingNotes() {
                            Button("Generate notes") { requestNotes() }
                                .buttonStyle(.borderedProminent).foregroundStyle(WaxUI.ink)
                                .disabled(!store.canRetry(meeting))
                        }
                    }
                    switch page {
                    case .notes: notes(meeting)
                    case .transcript: transcript(meeting)
                    case .ask: AskRecording(draft: $question, meeting: meeting, jump: jump)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 9)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: page) { previous, new in
                if previous == .ask { question.requestID = nil }
                if new != .transcript {
                    highlight = nil
                    returnPage = nil
                }
                if highlight == nil { proxy.scrollTo(id, anchor: .top) }
            }
            .task(id: scrollRequest) {
                guard page == .transcript, let highlight else { return }
                // Mount the transcript before looking up a row in its lazy stack.
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(highlight, anchor: .center)
                focusedQuote = highlight
            }
        }
    }

    private func heading(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meeting.title)
                .font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if meeting.sample {
                Label("Sample excerpts  ·  No audio", systemImage: "book")
                    .font(.subheadline).foregroundStyle(accent)
            } else {
                Text(meeting.metadata).font(.subheadline).foregroundStyle(WaxUI.muted)
                if let warning = meeting.silentTrackLabel {
                    Label(warning, systemImage: "mic.slash")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("silentRecordingWarning")
                    if meeting.hasOnlySilentAudio {
                        Text("Check microphone access and play back a short test before your next meeting.")
                            .font(.subheadline).foregroundStyle(WaxUI.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if meeting.interrupted == true {
                    Label("Recording interrupted. The transcript may be incomplete.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !meeting.transcript.isEmpty, (meeting.recordedOn?.count ?? 0) > 1,
                   let source = meeting.transcribedOn {
                    let provider = meeting.transcriptProvider.map { " · \($0)" } ?? ""
                    Text("Transcript from \(source.rawValue)\(provider)")
                        .font(.caption).foregroundStyle(WaxUI.muted)
                } else if let provider = meeting.transcriptProvider {
                    Text("Transcript · \(provider)")
                        .font(.caption).foregroundStyle(WaxUI.muted)
                }
                if let provider = meeting.notesProvider {
                    Text("Notes · \(provider)")
                        .font(.caption).foregroundStyle(WaxUI.muted)
                }
                if meeting.audioRetired {
                    let clean = store.index.pendingAudioRemoval(for: meeting.id).isEmpty &&
                        !store.peer.hasPendingInboxAudio(for: meeting.id)
                    Label(clean ? "No audio stored on iPhone" : "Audio cleanup pending",
                          systemImage: "waveform.slash")
                        .font(.caption).foregroundStyle(WaxUI.muted)
                } else if !meeting.tracks.isEmpty {
                    audioRetention(meeting)
                }
            }
        }
    }

    private func audioRetention(_ meeting: Meeting) -> some View {
        let kept = meeting.keepAudio == true
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label(kept ? "Audio kept indefinitely on iPhone" : "Audio expires \(meeting.audioDeletionDate)",
                  systemImage: kept ? "pin.fill" : "clock")
                .font(.caption).foregroundStyle(WaxUI.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                if kept { undoingKeep = true }
                else { store.setAudioKept(true, for: meeting.id) }
            } label: {
                Text(kept ? "Undo Keep" : "Keep audio")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(accent)
            .accessibilityHint(kept ? "Review the original 30-day deletion date" : "Save this meeting’s audio indefinitely on iPhone")
        }
    }

    private var pagePicker: some View {
        Picker("Meeting view", selection: $page) {
            ForEach(Page.allCases) { page in
                Text(page.rawValue).tag(page)
            }
        }
    }

    private func trackSelector(_ meeting: Meeting) -> some View {
        Menu {
            ForEach(meeting.tracks) { track in
                Button {
                    trackID = track.id
                } label: {
                    let name = "\(track.mic.rawValue) · \(WaxUI.clock(track.duration))" + (track.noSignal == true ? " · Silent" : "")
                    if track.id == selectedTrack?.id {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack {
                Image(systemName: selectedTrack?.noSignal == true ? "mic.slash" : "waveform")
                Text(selectedTrack?.mic.rawValue ?? "Choose audio")
                if selectedTrack?.noSignal == true {
                    Text("· Silent")
                } else if meeting.sourceTrackID == selectedTrack?.id {
                    Text("· Transcript source")
                }
                Image(systemName: "chevron.down")
            }.font(.subheadline).frame(minHeight: 44)
        }
    }

    private func notes(_ meeting: Meeting) -> some View {
        let notes = meeting.notes
        return VStack(alignment: .leading, spacing: 20) {
            MeetingShortcutDraft(meeting: meeting)
            section("Summary", action: notes.summary.isEmpty ? nil : .summary(notes.summary)) {
                if notes.summary.isEmpty {
                    Button("Write a summary") { editor = MeetingDraft(.summary(notes.summary)) }
                        .frame(minHeight: 44)
                } else {
                    Text(notes.summary).textSelection(.enabled)
                    if let sources = notes.summarySources, !sources.isEmpty {
                        let stamps = ForEach(sources, id: \.self) { offset in
                            SourceStamp(offset: offset, jump: jump, noteContext: "Summary",
                                        sourceLabel: "Show summary source")
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 18) { stamps }.fixedSize()
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 175 : 104),
                                                        alignment: .leading)], spacing: 0) { stamps }
                        }
                    }
                }
            }
            if let topics = notes.topics, !topics.isEmpty {
                DisclosureGroup {
                    ForEach(topics) { topic in
                        if let offset = topic.offset {
                            Button { jump(offset) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(WaxUI.clock(offset)).font(.subheadline.monospacedDigit())
                                        .foregroundStyle(accent)
                                    Text(topic.text).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.caption)
                                        .foregroundStyle(WaxUI.muted)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Show topic \(topic.text) at \(WaxUI.clock(offset))")
                        }
                    }
                } label: {
                    Label("Topics (\(topics.count))", systemImage: "list.bullet")
                        .font(.headline)
                        .frame(minHeight: 44)
                }
            }
            if !notes.decisions.isEmpty {
                section(notes.decisions.count == 1 ? "Decision" : "Decisions") {
                    ForEach(notes.decisions) { decision in
                        itemRow(decision, task: false)
                    }
                }
            }
            section("Action items", action: notes.tasks.isEmpty ? nil : .task(nil)) {
                if notes.tasks.isEmpty {
                    Button("Add an action item") { editor = MeetingDraft(.task(nil)) }
                        .frame(minHeight: 44)
                } else {
                    ForEach(notes.tasks) { task in
                        itemRow(task, task: true)
                    }
                }
            }
            if !notes.questions.isEmpty {
                section(notes.questions.count == 1 ? "Open question" : "Open questions") {
                    ForEach(Array(notes.questions.enumerated()), id: \.offset) { index, question in
                        let layout = typeSize >= .xxLarge
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
                        layout {
                            Text(question).textSelection(.enabled)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            if let offset = notes.sourceForQuestion(at: index) {
                                SourceStamp(offset: offset, jump: jump, noteContext: question,
                                            sourceLabel: "Show question source")
                            }
                        }
                    }
                }
            }
            if meeting.sample {
                Text("Changes to this example are temporary.").font(.footnote).foregroundStyle(WaxUI.muted)
            } else {
                Divider()
                section("My notes", action: meeting.myNotes == nil ? nil : .personal(meeting.myNotes)) {
                    if let personal = meeting.myNotes, !personal.isEmpty {
                        Text(personal).textSelection(.enabled)
                    } else {
                        Button("Add my own notes") { editor = MeetingDraft(.personal(meeting.myNotes)) }
                            .frame(minHeight: 44)
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, action: MeetingDraft.Subject? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let action {
                    Spacer()
                    let add = action == .task(nil)
                    Button { editor = MeetingDraft(action) } label: {
                        Image(systemName: add ? "plus" : "pencil")
                            .font(.body.weight(.semibold)).foregroundStyle(WaxUI.muted)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(add ? "Add action item" : "Edit \(title)")
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func itemRow(_ item: NoteItem, task: Bool) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            if task {
                taskControls(item)
            } else {
                Text(item.text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            if let offset = item.offset {
                SourceStamp(offset: offset, jump: jump,
                            noteContext: task ? "Action item “\(item.text)”" : "Decision “\(item.text)”")
            }
        }
    }

    private func taskControls(_ item: NoteItem) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Button {
                edit { current in
                    guard let index = current.notes.tasks.firstIndex(where: { $0.id == item.id }) else { return false }
                    current.notes.tasks[index].done.toggle()
                    return true
                }
            } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.done ? accent : .white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(item.done ? "Reopen \(item.text)" : "Complete \(item.text)")
            .padding(.leading, -10)
            Button { editor = MeetingDraft(.task(item)) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.text).strikethrough(item.done)
                        Image(systemName: "pencil").font(.caption)
                            .foregroundStyle(WaxUI.muted).accessibilityHidden(true)
                    }
                    let metadata = [item.owner, item.due].compactMap { $0 }.joined(separator: "  ·  ")
                    if !metadata.isEmpty {
                        Text(metadata).foregroundStyle(WaxUI.muted).font(.subheadline)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit or remove action item")
        }
    }

    @ViewBuilder
    private func transcript(_ meeting: Meeting) -> some View {
        if meeting.transcript.isEmpty {
            if meeting.hasOnlySilentAudio {
                ContentUnavailableView("No sound to transcribe", systemImage: "mic.slash")
            } else {
                ContentUnavailableView("No transcript yet", systemImage: "text.bubble")
            }
        } else {
            if meeting.transcriptProvider == VoiceService.transcribe.rawValue {
                Text("Times mark the start of each recorded section.").font(.footnote).foregroundStyle(WaxUI.muted)
            } else if meeting.transcriptProvider?.hasPrefix(VoiceService.astra.rawValue) == true {
                Text("Times are approximate. Voice numbers start over in each part.")
                    .font(.footnote).foregroundStyle(WaxUI.muted)
            }
            if meeting.sample {
                Toggle("Show English translations", isOn: $showTranslations)
                    .font(.subheadline)
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(meeting.transcript) { quote in
                    excerpt(quote, sample: meeting.sample)
                        .id(quote.id)
                }
            }
        }
    }

    private func excerpt(_ quote: Quote, sample: Bool) -> some View {
        let selected = highlight == quote.id
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 5) {
            layout {
                Text(WaxUI.clock(quote.offset)).font(.subheadline.monospacedDigit())
                    .foregroundStyle(accent)
                if let speaker = quote.speaker { Text(speaker).font(.headline) }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if selected {
                    Image(systemName: "bookmark.fill").foregroundStyle(accent)
                        .accessibilityLabel("Selected source")
                }
                if !sample {
                    Button { editor = MeetingDraft(.quote(quote)) } label: {
                        Image(systemName: "pencil").foregroundStyle(WaxUI.muted)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Edit speaker and text at \(WaxUI.clock(quote.offset))")
                }
            }
            Text(quote.text).textSelection(.enabled)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityFocused($focusedQuote, equals: quote.id)
            if sample, showTranslations, let translation = WaxSample.translation(at: quote.offset) {
                Text(translation).font(.subheadline).foregroundStyle(WaxUI.muted)
                    .padding(.top, 4).textSelection(.enabled)
                    .accessibilityLabel("English translation. \(translation)")
            }
            if let original = quote.originalText, original != quote.text {
                DisclosureGroup("Original transcription") {
                    Text(original).foregroundStyle(WaxUI.muted).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline)
                .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(selected ? accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, -10)
    }

    private func jump(_ offset: TimeInterval) {
        guard let meeting, let quote = meeting.transcript.first(where: { $0.offset == offset }) else {
            store.message = "That source is no longer in the transcript."
            return
        }
        reveal(quote.id)
    }

    private func reveal(_ quote: UUID, fromLibrary: Bool = false) {
        guard meeting?.transcript.contains(where: { $0.id == quote }) == true else {
            store.message = "That passage is no longer in the transcript."
            return
        }
        if !fromLibrary, page != .transcript { returnPage = page }
        highlight = quote
        page = .transcript
        scrollRequest = UUID()
    }
}

private extension Meeting {
    var audioDeletionDate: String { standardAudioExpiry.formatted(date: .abbreviated, time: .shortened) }

    var metadata: String {
        let sources = (recordedOn ?? Mic.allCases.filter { mic in tracks.contains { $0.mic == mic } })
            .map(\.rawValue).joined(separator: " + ")
        let stamp = "\(WaxUI.day(started)), \(WaxUI.time(started))"
        return sources.isEmpty ? stamp : "\(stamp)  ·  \(sources)"
    }

}
