import SwiftUI
import UIKit

struct FollowUpDraft: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var original: FollowUp?
    @State private var draft: FollowUp?
    @State private var copied = false
    @State private var discarding = false
    @FocusState private var focus: Field?

    private enum Field { case subject, body }

    init(notes: MeetingNotes) {
        let value = FollowUp(notes: notes)
        _original = State(initialValue: value)
        _draft = State(initialValue: value)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let binding = Binding($draft) {
                    editor(binding)
                } else {
                    ContentUnavailableView("No notes to share", systemImage: "envelope",
                        description: Text("Add a summary or an open action item in Notes, then try again."))
                }
            }
            .navigationTitle("Follow-up draft")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(draft != original)
            .alert("Discard draft edits?", isPresented: $discarding) {
                Button("Keep editing", role: .cancel) {}
                Button("Discard changes", role: .destructive) { dismiss() }
            } message: {
                Text("Copy or share any edits you want to keep. Your meeting notes won’t change.")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if draft == original { dismiss() } else { discarding = true }
                    }
                    .accessibilityIdentifier("followUp.done")
                }
                if focus != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { focus = nil }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("followUp.hideKeyboard")
                    }
                }
            }
        }
        .tint(accent)
    }

    private func editor(_ value: Binding<FollowUp>) -> some View {
        Form {
            Section {
                TextField("Subject", text: value.subject)
                    .font(.headline)
                    .focused($focus, equals: .subject)
                    .submitLabel(.next)
                    .onSubmit { focus = .body }
                    .accessibilityLabel("Email subject")
                    .accessibilityIdentifier("followUp.subject")
                TextEditor(text: value.body)
                    .font(.body)
                    .frame(minHeight: 310)
                    .focused($focus, equals: .body)
                    .accessibilityLabel("Email draft")
                    .accessibilityIdentifier("followUp.editor")
            } footer: {
                Text("Review before sharing. This draft leaves out the transcript and My notes. Edits stay here until you close it.")
                    .foregroundStyle(WaxUI.muted)
            }
            .listRowBackground(WaxUI.panel)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(WaxUI.ink.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { actions(value.wrappedValue) }
        .onChange(of: draft) { copied = false }
    }

    private func actions(_ value: FollowUp) -> some View {
        HStack(spacing: 12) {
            Button {
                UIPasteboard.general.setItems([["public.utf8-plain-text": value.plainText]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                copied = true
                UIAccessibility.post(notification: .announcement, argument: "Draft copied for ten minutes.")
            } label: {
                actionLabel(copied ? "Copied" : "Copy", icon: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(copied ? "Draft copied" : "Copy draft")
            .accessibilityHint("Copies the subject and body on this iPhone for ten minutes.")
            .accessibilityIdentifier("followUp.copy")
            ShareLink(item: value.body, subject: value.mailSubject.map { Text(verbatim: $0) }) {
                actionLabel("Share", icon: "square.and.arrow.up")
                    .foregroundStyle(WaxUI.ink)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Share draft")
            .accessibilityHint("Choose where to share the edited draft.")
            .accessibilityIdentifier("followUp.share")
        }
        .disabled(!value.canShare)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            if !typeSize.isAccessibilitySize { Text(title) }
        }
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 32)
    }
}
