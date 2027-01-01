import SwiftUI

/// A search never leaves the meeting screen, enters a backup or invokes a model.
struct TranscriptFinder: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.waxAccent) private var accent
    @FocusState private var typing: Bool
    @Binding var query: String
    let transcript: [Quote]
    let choose: (UUID) -> Void
    @State private var matches: [TranscriptMatch] = []
    @State private var completedQuery: String?

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Words or speaker", text: $query)
                        .focused($typing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .onSubmit { typing = false }
                        .accessibilityLabel("Words or speaker")
                        .frame(minHeight: 44)
                    if !query.isEmpty {
                        Button {
                            query = ""
                            typing = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(width: 44, height: 44)
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear transcript search")
                    }
                }
                .padding(.leading, 12)
                .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                if trimmed.isEmpty {
                    ContentUnavailableView("Find a passage", systemImage: "text.magnifyingglass",
                        description: Text("Search the original words or speaker labels on this iPhone."))
                } else if completedQuery != trimmed {
                    Spacer()
                    ProgressView("Searching transcript")
                    Spacer()
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: trimmed)
                } else {
                    List {
                        Section {
                            ForEach(matches) { match in
                                Button {
                                    choose(match.id)
                                    dismiss()
                                } label: {
                                    result(match).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("transcriptHit")
                                .accessibilityHint("Show this passage in the transcript")
                            }
                        } header: {
                            Text(matches.count == 1 ? "1 passage" : "\(matches.count) passages")
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.immediately)
                }
            }
            .navigationTitle("Find in transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
            .onAppear { typing = trimmed.isEmpty }
            .task(id: trimmed) {
                let term = trimmed
                guard !term.isEmpty else { matches = []; completedQuery = nil; return }
                do {
                    try await Task.sleep(for: .milliseconds(140))
                    let results = try await TranscriptMatch.find(term, in: transcript)
                    try Task.checkCancellation()
                    matches = results
                    completedQuery = term
                } catch { /* The next query superseded this one. */ }
            }
        }
    }

    private func result(_ hit: TranscriptMatch) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(WaxUI.clock(hit.offset)).monospacedDigit().foregroundStyle(accent)
                if let speaker = hit.speaker {
                    Text(speaker).fontWeight(.semibold)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Text("\(Text(hit.before))\(Text(hit.match).bold().foregroundStyle(accent))\(Text(hit.after))")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}
