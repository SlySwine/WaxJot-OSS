import SwiftUI

/// Retain the answer while visiting the cited excerpts. Never save questions to disk.
struct MeetingQuestion {
    var question = ""
    var request = ""
    var answers: [AnswerExcerpt] = []
    var failure = ""
    var requestID: UUID?
    var approvedSetup: UUID?
}

struct AskRecording: View {
    @Environment(\.waxAccent) private var accent
    @EnvironmentObject private var store: RecorderStore
    @ObservedObject private var chat = ChatGPTAccount.shared
    @State private var confirm = false
    @State private var setup = false
    @FocusState private var focused: Bool
    @Binding var draft: MeetingQuestion
    let meeting: Meeting
    let jump: (TimeInterval) -> Void

    var body: some View {
        if meeting.transcript.isEmpty {
            ContentUnavailableView("Transcript required", systemImage: "text.bubble",
                                   description: Text(meeting.hasOnlySilentAudio
                                       ? "The saved audio is silent, so there is nothing to transcribe."
                                       : "You can ask questions once the transcript is ready."))
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("Ask about this meeting").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if meeting.sample {
                    sampleQuestions
                } else if let service = store.processingSetup, canAsk(using: service) {
                    questionField(service)
                    if service.notes == .plan { ChatGPTPlanUsageView() }
                } else if store.processingSetup?.notes == .plan && chat.needsAccessCheck {
                    Text("Check ChatGPT access to ask questions. Your transcript is saved.").foregroundStyle(WaxUI.muted)
                    NavigationLink("Check ChatGPT access") { ChatGPTAccountView() }.frame(minHeight: 44)
                } else {
                    Text("Choose how to answer questions about this transcript.").foregroundStyle(WaxUI.muted)
                    Button("Set up notes & Ask") { setup = true }.frame(minHeight: 44)
                }
                if draft.requestID != nil {
                    ProgressView("Checking the transcript…")
                } else if !draft.answers.isEmpty {
                    answer
                } else if !draft.failure.isEmpty {
                    Text(draft.failure).foregroundStyle(WaxUI.muted)
                }
                if !meeting.sample, let service = store.processingSetup, canAsk(using: service) {
                    Text(service.notes == .offline
                         ? "Uses Apple Intelligence on this iPhone. Tap a time to check the transcript."
                         : "Shares your question and this transcript with \(service.notesDescription). Tap a time to check the source.")
                        .font(.footnote).foregroundStyle(WaxUI.muted)
                }
            }
            .sheet(isPresented: $setup) {
                ProcessingSheet()
            }
            .confirmationDialog("Ask \(store.processingSetup?.notesModelName ?? "ChatGPT")?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Send question and transcript") { submit() }
            } message: {
                Text("Only the question and transcript are shared. " +
                     (store.processingSetup?.notes == .plan ? "ChatGPT plan limits or credits apply." :
                        "OpenAI API charges and monitoring retention apply."))
            }
            .onChange(of: chat.activeID) { _, _ in
                if store.processingSetup?.notes == .plan { draft = MeetingQuestion(question: draft.question) }
            }
            .onChange(of: store.processingSetup?.id) { _, _ in draft = MeetingQuestion(question: draft.question) }
            .task(id: draft.requestID) {
                guard let id = draft.requestID else { return }
                do {
                    guard let setupID = draft.approvedSetup else { throw ProcessingAccessError.missing }
                    let service = try store.requireSetup(setupID)
                    let answers: [AnswerExcerpt]
                    if service.notes == .offline {
                        answers = try await LocalProcessor.answer(draft.request, transcript: meeting.transcript)
                            .map { AnswerExcerpt(text: $0.text, offsets: $0.offset.map { [$0] } ?? []) }
                    } else {
                        answers = try await store.answerWithAstra(draft.request, meeting: meeting, confirmedID: setupID)
                            .map { AnswerExcerpt(text: $0.text, offsets: $0.offset.map { [$0] } ?? []) }
                    }
                    guard draft.requestID == id, !Task.isCancelled else { return }
                    draft.answers = answers
                    if answers.isEmpty {
                        draft.failure = "I couldn’t find an answer in the transcript."
                    }
                } catch {
                    guard draft.requestID == id, !Task.isCancelled else { return }
                    draft.failure = error.localizedDescription
                }
                draft.requestID = nil
            }
        }
    }

    private var sampleQuestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try a sample answer, then tap a time to check the original words.")
                .font(.subheadline).foregroundStyle(WaxUI.muted)
            ForEach(WaxSample.Question.allCases) { question in
                let selected = draft.request == question.rawValue
                Button {
                    let answer = AnswerExcerpt(text: question.answer, offsets: question.offsets)
                    draft = MeetingQuestion(request: question.rawValue, answers: [answer])
                } label: {
                    HStack {
                        Text(question.rawValue).foregroundStyle(.white).multilineTextAlignment(.leading)
                        Spacer(minLength: 6)
                        Image(systemName: selected ? "checkmark" : "arrow.down.right")
                            .font(.subheadline.bold()).foregroundStyle(accent)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .frame(minHeight: 48)
                    .background(selected ? accent.opacity(0.16) : WaxUI.panel, in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func canAsk(using service: ProcessingSetup) -> Bool {
        service.notes != .plan || (chat.canUsePlan && chat.activeID == service.account && service.account != nil &&
                                   chat.supports(model: service.notesModel, effort: service.notesEffort))
    }

    private func submit() {
        guard let service = store.processingSetup, canAsk(using: service) else { return }
        let question = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, service.notes == .offline || AstraOutput.questionIssue(question) == nil else { return }
        draft = MeetingQuestion(question: question, request: question, requestID: UUID(), approvedSetup: service.id)
    }

    @ViewBuilder
    private func questionField(_ service: ProcessingSetup) -> some View {
        let question = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = service.notes == .offline ? nil : AstraOutput.questionIssue(question)
        if let issue {
            Label(issue.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.subheadline).foregroundStyle(accent)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            TextField("What was decided?", text: $draft.question, axis: .vertical)
                .focused($focused).lineLimit(1...5)
                .accessibilityHint(issue?.localizedDescription ?? "")
            Button {
                focused = false
                if store.processingSetup?.notes == .offline { submit() }
                else { confirm = true }
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Ask")
            .disabled(draft.requestID != nil || question.isEmpty || issue != nil)
        }
        .padding(.leading, 15).padding(.trailing, 5).padding(.vertical, 5)
        .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 16))
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(meeting.sample ? "Sample answer" : draft.request)
                .font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(draft.answers) { answer in
                Text(answer.text).textSelection(.enabled)
                if !answer.offsets.isEmpty {
                    let stamps = ForEach(answer.offsets, id: \.self) { offset in
                        SourceStamp(offset: offset, jump: jump)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 24) { stamps }
                        VStack(alignment: .leading) { stamps }
                    }
                }
            }
        }
    }
}

struct SourceStamp: View {
    @Environment(\.waxAccent) private var accent
    let offset: TimeInterval
    let jump: (TimeInterval) -> Void
    var noteContext: String? = nil
    var sourceLabel = "Show source"

    var body: some View {
        Button { jump(offset) } label: {
            HStack(spacing: 4) {
                if noteContext != nil {
                    Image(systemName: "link").font(.caption).accessibilityHidden(true)
                }
                Text(WaxUI.clock(offset)).font(.subheadline.monospacedDigit())
            }
            .foregroundStyle(accent)
            .fixedSize(horizontal: true, vertical: true)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(sourceLabel) at \(Duration.seconds(offset.rounded(.down)).formatted(.units(width: .wide)))")
        .accessibilityValue(noteContext ?? "")
    }
}
