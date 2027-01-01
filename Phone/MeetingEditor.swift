import SwiftUI

struct MeetingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.waxAccent) private var accent
    @State private var draft: MeetingDraft
    @State private var removing = false
    @State private var discarding = false
    @State private var failed = false
    @FocusState private var editingText: Bool
    private let initial: MeetingDraft
    private let commit: (MeetingDraft, Bool) -> Bool

    init(_ initial: MeetingDraft, commit: @escaping (MeetingDraft, Bool) -> Bool) {
        self.initial = initial
        self.commit = commit
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                switch draft.subject {
                case .summary:
                    textEditor(label: "Summary", height: 200)
                case .personal:
                    textEditor(label: "My notes", height: 240)
                    Text("These notes stay separate from generated notes. Sharing meeting text leaves them out.")
                        .font(.footnote).foregroundStyle(WaxUI.muted)
                        .listRowBackground(Color.clear)
                case .task:
                    taskForm
                case .quote(let quote):
                    transcriptForm(quote)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == initial { dismiss() } else { discarding = true }
                    }
                    .confirmationDialog("Discard your changes?", isPresented: $discarding, titleVisibility: .visible) {
                        Button("Discard changes", role: .destructive) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(draft == initial || !draft.canSave)
                }
            }
            .interactiveDismissDisabled(draft != initial)
            .alert("Couldn’t save changes", isPresented: $failed) {
                Button("OK") {}
            } message: {
                Text("This item may have changed or storage may be full. Copy your edits before closing.")
            }
            .onAppear {
                if draft.text.isEmpty { editingText = true }
            }
        }
        .tint(accent)
    }

    private func textEditor(label: String, height: CGFloat) -> some View {
        TextEditor(text: $draft.text)
            .frame(minHeight: height)
            .focused($editingText)
            .accessibilityLabel(label)
    }

    private var taskForm: some View {
        Group {
            Section("Action item") {
                TextField("What needs to happen?", text: $draft.text, axis: .vertical)
                    .accessibilityLabel("Action item")
                    .accessibilityIdentifier("edit.task")
                    .focused($editingText)
                    .lineLimit(1...8)
                Toggle("Completed", isOn: $draft.done)
            }
            Section {
                TextField("Owner", text: $draft.owner, axis: .vertical)
                    .accessibilityLabel("Owner")
                    .accessibilityIdentifier("edit.owner")
                    .textInputAutocapitalization(.words)
                TextField("Due date", text: $draft.due, axis: .vertical)
                    .accessibilityLabel("Due date")
                    .accessibilityIdentifier("edit.due")
            } header: {
                Text("Owner and due date")
            } footer: {
                Text("Both fields are optional. Dates are saved as text.")
            }
            if draft.canRemove {
                Button("Remove action item", role: .destructive) { removing = true }
                    .confirmationDialog("Remove this action item?", isPresented: $removing, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { save(removing: true) }
                    }
            }
        }
    }

    @ViewBuilder
    private func transcriptForm(_ quote: Quote) -> some View {
        let original = quote.originalText ?? quote.text
        Section("Speaker at \(WaxUI.clock(quote.offset))") {
            TextField("Speaker name (optional)", text: $draft.speaker, axis: .vertical)
                .accessibilityLabel("Speaker name (optional)")
                .accessibilityIdentifier("edit.speaker")
                .textInputAutocapitalization(.words)
        }
        Section {
            textEditor(label: "Transcript text", height: 125)
        } header: {
            Text("Transcript text")
        } footer: {
            Text("Changes apply to this excerpt. To update the summary and action items, choose Regenerate notes in the meeting menu.")
        }
        Section("Original transcription") {
            Text(original).textSelection(.enabled)
            if draft.text != original {
                Button("Restore original text") { draft.text = original }
            }
        }
    }

    private func save(removing: Bool = false) {
        if commit(draft, removing) {
            dismiss()
        } else {
            failed = true
        }
    }
}
