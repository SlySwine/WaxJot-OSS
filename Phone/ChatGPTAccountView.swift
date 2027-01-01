#if os(iOS)
import SwiftUI

struct ChatGPTPlanUsageView: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { content }
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private var content: some View {
        Text("Using ChatGPT plan")
        Link("Manage usage", destination: ChatGPTAccount.usageURL)
    }
}

struct ChatGPTAccountView: View {
    @ObservedObject private var account = ChatGPTAccount.shared
    @State private var removing: ChatGPTAccount.Option?

    var body: some View {
        Form {
            Section {
                Text("Use an eligible ChatGPT Plus or Pro plan for notes and questions about meeting text. You can leave cloud audio off.")
                Text("Audio processing uses the separate OpenAI API when enabled.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                Text("Signing in shares no meetings. Only send text with everyone’s permission. Plan limits or credit charges may apply.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            } header: {
                Text("Optional preview")
            }
            if let progress = account.progress {
                Section { ProgressView(progress) }
            }
            if let message = account.message {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                    if account.storageUnavailable {
                        Button("Try again") { account.reload() }
                    }
                }
            }
            if !account.storageUnavailable {
                ForEach(account.options) { option in
                    accountSection(option)
                }
                Section {
                    continueButton(nil)
                } header: {
                    Text(account.options.isEmpty ? "Connect an account" : "Add an account or workspace")
                } footer: {
                    Text("iOS opens a secure OpenAI sign-in window. WaxJot never sees your password. Account credentials stay in this iPhone’s Keychain.")
                }
                .disabled(account.progress != nil)
            }
            Section("Account controls") {
                Link("Manage usage", destination: ChatGPTAccount.usageURL)
                Text("Sign out to clear this account’s tokens. The account label stays here so you can reconnect. You can remove it after signing out.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("ChatGPT account")
        .navigationBarTitleDisplayMode(.inline)
        .alert("You’re using your ChatGPT plan", isPresented: Binding(
            get: { account.showWelcome },
            set: { if !$0 { account.acknowledgeWelcome() } }
        )) {
            Button("Got it", role: .cancel) {}
        } message: {
            Text("Eligible requests you approve use your ChatGPT plan or credits. Manage usage and limits in ChatGPT settings.")
        }
        .confirmationDialog("Forget this account on this iPhone?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { option in
            Button("Forget account", role: .destructive) { account.forget(option.id) }
        } message: { _ in
            Text("This removes the saved registration here. Disconnect WaxJot in ChatGPT settings to remove its access there.")
        }
    }

    private func accountSection(_ option: ChatGPTAccount.Option) -> some View {
        Section {
            Text(verbatim: option.label).privacySensitive()
            if option.selected {
                activeAccount(option)
            } else {
                continueButton(option.id)
            }
            if option.signedIn {
                Button("Sign out", role: .destructive) {
                    Task { await account.signOut(option.id) }
                }
            } else {
                Button("Forget this account", role: .destructive) { removing = option }
            }
        } header: {
            Text(option.selected ? "Current account" : option.signedIn ? "Other account" : "Signed out")
        }
        .disabled(account.progress != nil)
    }

    @ViewBuilder
    private func activeAccount(_ option: ChatGPTAccount.Option) -> some View {
        if account.canUsePlan {
            if account.models.count == 1, let model = account.models.first {
                LabeledContent("Available model", value: model.name)
            } else {
                LabeledContent("Available models", value: account.models.count.formatted())
            }
            Text("Choose your model and reasoning level for Notes & Ask in Transcription & notes.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Refresh model list") { Task { await account.checkModel() } }
        } else if account.needsPermission {
            Text("Signed in without plan access. Allow plan use to request notes with ChatGPT.")
            Button("Review plan permissions") {
                Task { await account.signIn(option.id, consent: true) }
            }
        } else if account.needsAccessCheck {
            Button("Check ChatGPT access") { Task { await account.checkModel() } }
                .accessibilityIdentifier("checkChatGPTAccess")
            Text("This reloads the model list for this account. It won’t send a meeting or repeat a request.")
                .font(.footnote).foregroundStyle(.secondary)
            continueButton(option.id)
        } else {
            Text("Check which models this account can use for Notes & Ask.")
            Button("Check model availability") { Task { await account.checkModel() } }
            continueButton(option.id)
        }
    }

    private func continueButton(_ id: UUID?) -> some View {
        Button {
            Task { await account.signIn(id) }
        } label: {
            Text("Continue with ChatGPT")
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(.white, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(id == nil ? "Register a new ChatGPT account or workspace" : "Reconnect this saved account")
    }
}
#endif
