import SwiftUI

struct ShareMeeting: View {
    let meeting: Meeting
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected: MeetingShare = .notes

    var body: some View {
        let options = MeetingShare.choices(for: meeting)
        let scope = options.contains(selected) ? selected : options.first ?? .notes
        let body = scope.text(for: meeting)
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if options.count > 1 {
                    if typeSize.isAccessibilitySize {
                        optionsPicker(options).pickerStyle(.menu)
                    } else {
                        optionsPicker(options).pickerStyle(.segmented)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Review before sharing. Audio, My notes and unsaved drafts stay private.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("meetingShare.preview")
                            .padding(16)
                            .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .id(scope)
                ShareLink(item: body, subject: Text(verbatim: meeting.title)) {
                    Label(scope == .notes ? "Share notes" : scope == .transcript ? "Share transcript" : "Share notes and transcript",
                          systemImage: "square.and.arrow.up")
                        .foregroundStyle(WaxUI.ink)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("meetingShare.action")
                .disabled(body.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .navigationTitle("Share meeting text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private func optionsPicker(_ choices: [MeetingShare]) -> some View {
        Picker("Include", selection: $selected) {
            ForEach(choices) { option in Text(option.rawValue).tag(option) }
        }
        .accessibilityIdentifier("meetingShare.scope")
    }
}
