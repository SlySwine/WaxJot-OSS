import SwiftUI

/// Keep a saved model visible if a catalog refresh temporarily withdraws it.
/// A user selection can pick a new effort, a refresh cannot grant new consent.
struct PlanModelPicker: View {
    let models: [ChatGPTPlanModel]
    @Binding var model: String
    @Binding var effort: ReasoningEffort
    @Environment(\.waxAccent) private var accent

    private var selected: ChatGPTPlanModel? { models.first { $0.slug == model } }

    var body: some View {
        Picker("Model", selection: Binding(get: { model }, set: { slug in
            guard let option = models.first(where: { $0.slug == slug }) else { return }
            model = slug
            if !option.efforts.contains(effort) { effort = option.defaultEffort }
        })) {
            if selected == nil { Text("Choose a model").tag(model) }
            ForEach(models) { Text($0.name).tag($0.slug) }
        }
        .tint(accent)
        .accessibilityIdentifier("notesModel")
        if let selected {
            // A catalog update can withdraw the saved effort while keeping
            // the same model. Let the owner explicitly accept its new default.
            if selected.efforts == [.automatic] && effort == .automatic {
                LabeledContent("Reasoning", value: "Model default")
            } else {
                Picker("Reasoning", selection: $effort) {
                    if !selected.efforts.contains(effort) { Text("Choose a level").tag(effort) }
                    ForEach(selected.efforts, id: \.self) { Text($0.label).tag($0) }
                }
                .tint(accent)
                .accessibilityIdentifier("notesReasoning")
            }
        }
        if selected?.efforts.contains(effort) != true {
            Text("Choose a model and reasoning level available on this ChatGPT account.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// A paired private Site has one billing policy. No secondary provider or
/// fallback switch can convert a question or summary into an API request.
struct PrivateSiteSettings: View {
    let site: PairedSite
    @EnvironmentObject private var store: RecorderStore
    @ObservedObject private var chat = ChatGPTAccount.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.waxAccent) private var accent
    @State private var initialized = false
    @State private var automatic = false
    @State private var limitAutomatic = false
    @State private var hours = 60
    @State private var voice: VoiceService = .astra
    @State private var audioEffort: ReasoningEffort = .low
    @State private var notesModel = AstraTransport.model
    @State private var notesEffort: ReasoningEffort = .medium
    @State private var checking: Task<Void, Never>?
    @State private var review = false
    @State private var forget = false
    @State private var disconnect = false
    @State private var status: String?
    @State private var configured: Bool?
    @State private var error: String?

    private var notesName: String {
        chat.models.first { $0.slug == notesModel }?.name ?? notesModel
    }
    private var audioName: String {
        voice == .astra ? "\(voice.rawValue) · \(audioEffort.label)" : voice.rawValue
    }
    private var hasValidSelection: Bool {
        !chat.canUsePlan || chat.supports(model: notesModel, effort: notesEffort)
    }

    private var audioOptions: some View {
        Section {
            Picker("Model", selection: $voice) {
                Text(VoiceService.astra.rawValue).tag(VoiceService.astra)
                Text(VoiceService.transcribe.rawValue).tag(VoiceService.transcribe)
            }
            .tint(accent)
            .accessibilityIdentifier("audioModel")
            if voice == .astra {
                Picker("Reasoning", selection: $audioEffort) {
                    ForEach(ReasoningEffort.audioChoices, id: \.self) { Text($0.label).tag($0) }
                }
                .tint(accent)
                .accessibilityIdentifier("audioReasoning")
            } else {
                LabeledContent("Reasoning", value: "Not supported")
            }
            NavigationLink {
                AstraUsageView(service: voice)
            } label: { Label("API audio usage", systemImage: "timer") }
            NavigationLink {
                ProcessingCosts(service: voice, includeNotes: false, audioOnly: true)
            } label: { Label("Estimate monthly usage", systemImage: "chart.bar") }
        } header: {
            Text("Transcription · OpenAI API")
        } footer: {
            Text(voice == .astra
                 ? "Astra estimates speaker labels and timestamps. Higher reasoning can take longer and use more API credits."
                 : "GPT-Transcribe returns the original words. Times mark the start of each short section. This model has no reasoning setting.")
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    WaxMark(size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Private connection").font(.headline)
                        Text(site.origin.host() ?? "").privacySensitive().font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 5)
                if let status {
                    Label(status, systemImage: configured == true ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(accent)
                }
                Button("Check connection") { check(saving: false) }
                    .accessibilityIdentifier("checkSite")
            } footer: {
                Text("A connection check never sends audio or uses model credits.")
            }
            audioOptions
            Section {
                NavigationLink { ChatGPTAccountView() } label: {
                    Label(chat.activeID == nil ? "Connect ChatGPT" : "ChatGPT account", systemImage: "person.crop.circle")
                }
                if chat.canUsePlan {
                    if let label = chat.activeLabel { Text(label).font(.subheadline).foregroundStyle(.secondary) }
                    PlanModelPicker(models: chat.models, model: $notesModel, effort: $notesEffort)
                    ChatGPTPlanUsageView()
                }
                #if DEBUG && targetEnvironment(simulator)
                if !chat.canUsePlan, ProcessInfo.processInfo.arguments.contains("-WaxJotCatalogPreview") {
                    // Exercise the same pickers without faking a grant or enabling text requests.
                    PlanModelPicker(models: [
                        ChatGPTPlanModel(slug: AstraTransport.model, name: "GPT-6.3 Astra"),
                        ChatGPTPlanModel(slug: "test-fast", name: "Demo Fast", levels: [.low, .high]),
                        ChatGPTPlanModel(slug: "test-simple", name: "Demo Simple")
                    ], model: $notesModel, effort: $notesEffort)
                }
                #endif
            } header: {
                Text("Notes & Ask · ChatGPT")
            } footer: {
                if chat.needsAccessCheck {
                    Text("You’re still signed in. Open ChatGPT account and choose Check ChatGPT access before using Notes & Ask.")
                } else {
                    Text(chat.canUsePlan
                         ? "English notes and answers use your ChatGPT plan. Only transcript text and questions are sent. If you reach a limit, notes wait."
                         : "Sign in to write notes and ask questions. You can save transcripts without signing in. Notes never use your API budget.")
                }
            }
            Section {
                AutomaticProcessingToggle(automatic: $automatic, error: $error)
                if automatic {
                    Toggle("Limit automatic audio", isOn: $limitAutomatic)
                    if limitAutomatic {
                        Stepper("Review after \(hours) hours per month", value: $hours, in: 1...744)
                        let cost = voice.approximateCost(seconds: Double(hours) * 3600)
                        Text("About \(cost.formatted(.currency(code: "USD"))) at example rates. Manual sends and retries count. If a meeting won’t fit, WaxJot asks before sending it. This setting can’t cap your API bill.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if checking != nil {
                    ProgressView("Checking private connection…")
                } else {
                    Button(chat.canUsePlan ? "Review and save" : "Review audio only") { review = true }
                        .disabled(store.busy || store.currentID != nil || chat.progress != nil || !hasValidSelection)
                        .accessibilityIdentifier("reviewProcessing")
                }
            } footer: {
                Text("Ask everyone before recording and sharing. The Watch clears its copy after transfer. iPhone keeps voice memos for 30 days from recording unless you choose Keep. One microphone goes through your private Site to OpenAI. API monitoring logs may retain content for up to 30 days, with exceptions.")
            }
            Section {
                if store.processingSetup != nil {
                    Button("Pause processing", role: .destructive) { disconnect = true }
                }
                Button("Forget private Site", role: .destructive) { forget = true }
            } footer: {
                Text("Pausing keeps your connection. Forgetting removes the Site credential from this iPhone. You’ll need to pair with your Mac again.")
            }
        }
        .disabled(checking != nil)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let setup = store.processingSetup, setup.siteID == site.id, setup.origin == site.origin {
                voice = setup.voice
                audioEffort = setup.audioEffort
                notesModel = setup.notesModel
                notesEffort = setup.notesEffort
                automatic = setup.automatic
                limitAutomatic = setup.automaticAstraHours != nil
                hours = setup.automaticAstraHours ?? 60
            }
            #if DEBUG && targetEnvironment(simulator)
            let args = ProcessInfo.processInfo.arguments
            if !chat.canUsePlan, args.contains("-WaxJotPairingPreview"), args.contains("-WaxJotCatalogPreview"),
               args.contains("-WaxJotWithdrawnEffortPreview") {
                notesModel = "test-simple"
                notesEffort = .high
            }
            #endif
        }
        .task { await chat.refreshLegacyCatalogIfNeeded() }
        .onChange(of: chat.activeID) { _, _ in automatic = false }
        .onChange(of: voice) { _, _ in status = nil }
        .onChange(of: audioEffort) { _, _ in status = nil }
        .onDisappear { checking?.cancel() }
        .navigationTitle("Transcription & notes")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(automatic ? "Send future meetings automatically?" : "Confirm each meeting before sending?",
                            isPresented: $review, titleVisibility: .visible) {
            Button(automatic ? "Enable automatic processing" : "Ask each time") { check(saving: true) }
        } message: {
            Text("\(audioName) transcribes one microphone using API credits. Charges can apply after credits run out. " +
                (chat.canUsePlan ? "\(notesName) · \(notesEffort.label) uses your ChatGPT plan for notes and questions." : "No notes will be requested.") +
                (automatic && limitAutomatic ? " Automatic sends pause before exceeding \(hours) hours in the month." : "") +
                " Prior recordings require separate approval. OpenAI may retain content in monitoring logs.")
        }
        .confirmationDialog("Stop new requests?", isPresented: $disconnect, titleVisibility: .visible) {
            Button("Pause processing", role: .destructive) {
                do { try store.changeProcessing(nil); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("Already sent material can’t be recalled. Voice memos keep their existing deletion dates.")
        }
        .confirmationDialog("Remove this iPhone’s Site connection?", isPresented: $forget, titleVisibility: .visible) {
            Button("Forget Site", role: .destructive) {
                do { try store.forgetSite(); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }
        .alert("Check connection", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func check(saving: Bool) {
        guard checking == nil else { return }
        if saving && !automatic {
            do { try store.turnOffAutomaticProcessing() }
            catch { self.error = error.localizedDescription; return }
        }
        let approvedAccount = chat.canUsePlan ? chat.activeID : nil
        let choice = ProcessingSetup(voice: voice, notes: .plan, origin: site.origin,
            account: approvedAccount, automaticSince: automatic ? Date() : nil, siteID: site.id,
            automaticAstraHours: automatic && limitAutomatic ? hours : nil,
            audioEffort: audioEffort, notesModel: notesModel, notesEffort: notesEffort,
            notesDisplayName: approvedAccount == nil ? nil : notesName)
        checking = Task { @MainActor in
            defer { checking = nil }
            do {
                let ready = try await site.transport(audioEffort: choice.audioEffort,
                                                     transcribe: choice.voice == .transcribe).verifySite()
                try Task.checkCancellation()
                configured = ready
                status = ready ? "Site reached. API key configured." : "Site reached. Waiting for API setup."
                guard saving else { return }
                guard ready else {
                    error = "Your private Site is paired. Add your project key through OpenAI Developers before sending audio."
                    return
                }
                try store.changeProcessing(choice)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                configured = nil
                status = nil
                self.error = error.localizedDescription
            }
        }
    }
}
