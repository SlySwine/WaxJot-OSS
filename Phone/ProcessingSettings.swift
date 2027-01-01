import SwiftUI

struct ProcessingSettings: View {
    @EnvironmentObject private var store: RecorderStore
    @ObservedObject private var chat = ChatGPTAccount.shared
    @Environment(\.waxAccent) private var accent

    var body: some View {
        Section {
            NavigationLink {
                ProcessingEditor(current: store.processingSetup)
            } label: {
                LabeledContent {
                    Text(store.processingSetup?.voice.rawValue ?? (store.pairedSite != nil ? "Paired" : "Set up")).foregroundStyle(accent)
                } label: {
                    Label("Transcription & notes", systemImage: "waveform")
                }
            }
            .accessibilityIdentifier("processingSetup")
            NavigationLink {
                ChatGPTAccountView()
            } label: {
                LabeledContent {
                    if chat.canUsePlan { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent) }
                } label: { Label("ChatGPT account", systemImage: "person.crop.circle") }
            }
            .accessibilityIdentifier("chatGPTAccount")
            if store.processingSetup?.notes == .plan && chat.canUsePlan &&
                store.processingSetup?.account == chat.activeID {
                ChatGPTPlanUsageView()
            }
        } header: {
            Text("Meetings")
        } footer: {
            if let setup = store.processingSetup {
                if setup.siteID != nil && setup.account == nil {
                    Text("Audio only. Connect ChatGPT and save your choices to enable notes.")
                } else if setup.notes == .plan && chat.needsAccessCheck {
                    Text("Open ChatGPT account and check access before trying again.")
                } else if setup.notes == .plan && (!chat.canUsePlan || setup.account != chat.activeID) {
                    Text("Your ChatGPT connection changed. Update Transcription & notes before sending another meeting.")
                } else {
                    Text("\(setup.automatic || !setup.remote ? "Automatic" : "Ask first") · English notes with \(setup.notesDescription)")
                }
            } else {
                if store.pairedSite != nil {
                    Text("Your private Site is paired. Connect ChatGPT for notes, then review Transcription & notes before sending audio.")
                } else {
                    Text("Nothing is sent until you choose a service. ChatGPT sign-in supports text. Sending audio needs a separate OpenAI API connection.")
                }
            }
        }
        if store.processingSetup?.voice == .offline { TranscriptionSettings() }
    }
}

struct ProcessingSheet: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ProcessingEditor(current: store.processingSetup)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("closeProcessing")
                    }
                }
        }
    }
}

/// Turning on is a draft until review. Turning off withdraws only the saved
/// approval, even when the user cannot currently verify other settings.
struct AutomaticProcessingToggle: View {
    @EnvironmentObject private var store: RecorderStore
    @Binding var automatic: Bool
    @Binding var error: String?
    var localOnly = false
    @State private var stopped = false

    var body: some View {
        if !localOnly {
            Toggle("Process new meetings automatically", isOn: Binding(get: { automatic }, set: { enabled in
                if enabled { automatic = true } else { turnOff() }
            }))
        }
        if store.processingSetup?.automatic == true {
            if automatic && !localOnly {
                Text("Turning this off immediately pauses pending requests, even offline. Restarting a partial transcription may cost extra.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                // Editing a provider clears the proposed switch. That alone
                // is not a request to change the current connection.
                Text("Automatic sending is still on for your saved connection until you turn it off or save these changes.")
                    .font(.footnote)
                Button("Turn off automatic sending now", action: turnOff)
            }
        } else if stopped && !automatic {
            Text("Automatic sending is off. Only other changes need to be saved.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func turnOff() {
        let wasEnabled = store.processingSetup?.automatic == true
        do {
            try store.turnOffAutomaticProcessing()
            stopped = wasEnabled
        } catch {
            self.error = error.localizedDescription
        }
        automatic = store.processingSetup?.automatic == true
    }
}

struct ProcessingEditor: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var chat = ChatGPTAccount.shared
    @Environment(\.waxAccent) private var accent
    @State private var voice: VoiceService
    @State private var notes: NotesService
    @State private var notesModel: String
    @State private var notesEffort: ReasoningEffort
    @State private var address: String
    @State private var code = ""
    @State private var automatic: Bool
    @State private var review = false
    @State private var removing = false
    @State private var connectionTask: Task<Void, Never>?
    @State private var problem: String?
    @FocusState private var editing: Bool

    init(current: ProcessingSetup?) {
        _voice = State(initialValue: current?.voice ?? .astra)
        _notes = State(initialValue: current?.notes ?? .plan)
        _notesModel = State(initialValue: current?.notesModel ?? AstraTransport.model)
        _notesEffort = State(initialValue: current?.notesEffort ?? .medium)
        _address = State(initialValue: current?.origin?.absoluteString ?? "")
        _automatic = State(initialValue: current?.automatic ?? false)
    }

    private var needsRelay: Bool { voice != .offline || notes == .project }
    private var localOnly: Bool { voice == .offline && notes == .offline }
    private var reusePairing: Bool {
        !address.isEmpty && address == store.processingSetup?.origin?.absoluteString &&
        code.isEmpty && store.processingSetup?.pairingToken != nil
    }
    private var canConnect: Bool {
        if notes == .plan && (!chat.canUsePlan || chat.progress != nil ||
           !chat.supports(model: notesModel, effort: notesEffort)) { return false }
        if !needsRelay { return true }
        return reusePairing || (URL(string: address).map(AstraTransport.isValidRelay) == true &&
            AstraTransport.isValidPairingToken(code))
    }

    var body: some View {
        if let site = store.pairedSite {
            PrivateSiteSettings(site: site)
        } else {
            standard
        }
    }

    private var standard: some View {
        Form {
            providers
            if notes == .plan { signIn }
            if needsRelay { pairing }
            saveSection
            if store.processingSetup != nil {
                Section {
                    Button("Disconnect processing", role: .destructive) { removing = true }
                } footer: {
                    Text("Removes this pairing and stops automatic processing. Sign out of ChatGPT separately under ChatGPT account.")
                }
            }
        }
        .disabled(connectionTask != nil)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Transcription & notes")
        .navigationBarTitleDisplayMode(.inline)
        .task { await chat.refreshLegacyCatalogIfNeeded() }
        .onDisappear { connectionTask?.cancel() }
        .onChange(of: voice) { _, value in
            if value != .offline && notes == .offline { notes = .plan }
            automatic = false
        }
        .onChange(of: notes) { _, _ in automatic = false }
        .onChange(of: address) { _, _ in automatic = false }
        .onChange(of: chat.activeID) { _, _ in automatic = false }
        .confirmationDialog(automatic && !localOnly ? "Send future meetings automatically?" : "Use these settings?",
                            isPresented: $review, titleVisibility: .visible) {
            Button(automatic && !localOnly ? "Enable automatic processing" : "Save settings", action: save)
        } message: {
            Text(confirmation)
        }
        .confirmationDialog("Disconnect processing?", isPresented: $removing, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                do { try store.changeProcessing(nil); dismiss() }
                catch { problem = error.localizedDescription }
            }
        } message: {
            Text("Stops new requests and clears your pairing code. Anything already sent can’t be recalled. Unfinished recordings stay available for retry or discard.")
        }
        .alert("Check your setup", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) { Button("OK") { problem = nil } } message: { Text(problem ?? "") }
    }

    private var providers: some View {
        Section {
            Picker("Transcription", selection: $voice) {
                ForEach([VoiceService.astra, .transcribe, .offline], id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("voiceService")
            Picker("Notes & Ask", selection: $notes) {
                Text("ChatGPT plan").tag(NotesService.plan)
                Text("OpenAI API").tag(NotesService.project)
                if voice == .offline { Text("On iPhone").tag(NotesService.offline) }
            }
            .accessibilityIdentifier("notesService")
            if voice != .offline {
                NavigationLink {
                    ProcessingCosts(service: voice, includeNotes: notes == .project)
                } label: {
                    Label("Estimate monthly usage", systemImage: "chart.bar")
                }
            }
        } header: {
            Text("Your recording")
        } footer: {
            switch voice {
            case .astra:
                Text("GPT-6.3 Astra listens to the selected recording. Voice labels restart in each section and times are estimates. OpenAI may retain content in monitoring logs for up to 30 days or longer in exceptional cases.")
            case .transcribe:
                Text("OpenAI’s speech model receives the selected recording. Each timestamp marks the start of a short section. OpenAI lists no content retention for this transcription endpoint. Notes have separate data controls.")
            case .offline:
                Text("Audio stays on your devices. Choose a language in Settings after saving. The notes service receives only text.")
            }
        }
    }

    private var signIn: some View {
        Section {
            NavigationLink { ChatGPTAccountView() } label: {
                Label(chat.needsAccessCheck ? "Check ChatGPT access" :
                        (chat.canUsePlan ? "ChatGPT account" : "Connect ChatGPT"), systemImage: "person.crop.circle")
            }
            if chat.canUsePlan {
                if let label = chat.activeLabel { Text(label).font(.subheadline).foregroundStyle(.secondary) }
                PlanModelPicker(models: chat.models, model: $notesModel, effort: $notesEffort)
                ChatGPTPlanUsageView()
            }
        } header: {
            Text("Notes & Ask · ChatGPT")
        } footer: {
            Text("Your ChatGPT plan handles English notes and questions. Audio never goes through this sign-in.")
        }
    }

    private var pairing: some View {
        Section {
            TextField("https://your-relay.example", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .textContentType(.URL).focused($editing)
                .accessibilityLabel("Private relay address")
            SecureField(reusePairing ? "Using saved pairing code" : "WaxJot pairing code", text: $code)
                .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editing)
                .accessibilityLabel("WaxJot pairing code")
            if !code.isEmpty && !AstraTransport.isValidPairingToken(code) {
                Text("Use a WaxJot code beginning with wj_. Keep API keys and passwords out of this field.")
                    .font(.footnote).foregroundStyle(accent)
            }
            NavigationLink("How to connect") { PairingHelp() }
        } header: {
            Text("Private OpenAI API connection")
        } footer: {
            Text("Use only a server you control. It can read what you send. Your server holds your OpenAI API key. WaxJot keeps the pairing code in this iPhone’s Keychain.")
        }
    }

    private var saveSection: some View {
        Section {
            AutomaticProcessingToggle(automatic: $automatic, error: $problem, localOnly: localOnly)
            if connectionTask != nil {
                ProgressView("Checking connection…")
            } else {
                Button(localOnly ? "Use on-device processing" : needsRelay ? "Verify and save" : "Save settings") {
                    editing = false
                    review = true
                }
                .disabled(!canConnect || store.currentID != nil || store.busy)
            }
        } footer: {
            if !localOnly {
                Text("Get permission before sharing. The API can use paid credits after grants run out. Saving checks the connection without sending a recording. Earlier meetings still require confirmation.")
            } else {
                Text("Meetings will process on this iPhone. Nothing is sent to OpenAI.")
            }
        }
    }

    private var confirmation: String {
        if localOnly { return "Process new recordings and notes on this iPhone. Pending requests stop." }
        var lines = [voice == .offline ? "Audio stays on your devices." :
            "One microphone recording goes through \(address) to \(voice.rawValue). OpenAI API charges apply."]
        let provider = notes == .plan ? "\(notesName) · \(notesEffort.label)" : notes.provider
        lines.append("Transcript text goes to \(provider) for notes and questions.")
        if notes == .plan { lines.append("Your ChatGPT plan limits or credits apply.") }
        if voice == .astra || notes == .project {
            lines.append("OpenAI’s default monitoring logs may include content for up to 30 days, with exceptions.")
        }
        lines.append(automatic ? "Applies to new meetings only. Get permission each time." : "You approve each meeting separately.")
        return lines.joined(separator: "\n\n")
    }

    private var notesName: String {
        chat.models.first { $0.slug == notesModel }?.name ?? notesModel
    }

    private func save() {
        guard canConnect, connectionTask == nil else { return }
        if !automatic || localOnly {
            do { try store.turnOffAutomaticProcessing() }
            catch { problem = error.localizedDescription; return }
        }
        let url = needsRelay ? URL(string: address) : nil
        let token = reusePairing ? store.processingSetup?.pairingToken : code
        let selectedAccount = notes == .plan ? chat.activeID : nil
        connectionTask = Task { @MainActor in
            defer { connectionTask = nil }
            do {
                if let url, let token {
                    let supported = try await AstraTransport(relay: url, pairingToken: token).verifyRelay()
                    if voice == .astra && !supported {
                        problem = "This relay has direct Astra audio turned off. Enable it on your server or choose GPT-Transcribe."
                        return
                    }
                }
                try Task.checkCancellation()
                let setup = ProcessingSetup(voice: voice, notes: notes, origin: url,
                    pairingToken: token, account: selectedAccount, automaticSince: automatic && !localOnly ? Date() : nil,
                    notesModel: notes == .plan ? notesModel : AstraTransport.model,
                    notesEffort: notes == .plan ? notesEffort : .medium,
                    notesDisplayName: notes == .plan ? notesName : nil)
                try store.changeProcessing(setup)
                code = ""
                dismiss()
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
