import SwiftUI

struct RecoveryNotice: View {
    @EnvironmentObject private var store: RecorderStore
    @State private var removing: CaptureJournal?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let id = store.recoveringID,
               let entry = store.recoveryQueue.first(where: { $0.track.id == id }) {
                ProgressView("Recovering audio")
                Text(entry.meeting.title).font(.footnote).lineLimit(2)
            } else {
                Label("Interrupted recording", systemImage: "waveform.badge.exclamationmark")
                    .font(.headline)
                Text("The original is saved. Some damage can’t be repaired. Discarding it may erase the only copy.")
                    .foregroundStyle(.secondary)
                Button("Retry recovery", action: store.retryRecovery)
                    .disabled(store.busy || store.currentID != nil)
                ForEach(store.recoveryQueue, id: \.track.id) { entry in
                    #if os(iOS)
                    if store.meetings.contains(where: { $0.id == entry.meeting.id }) {
                        Text("Manage this audio in “\(entry.meeting.title)”.").font(.footnote)
                    } else if entry.meeting.keepAudio == true {
                        Text("Keeping “\(entry.meeting.title)”. You can change this after recovery.").font(.footnote)
                    } else {
                        Text("“\(entry.meeting.title)” audio expires \(entry.meeting.standardAudioExpiry.formatted(date: .abbreviated, time: .shortened)).")
                            .font(.footnote)
                        Button("Keep audio") { store.keepInterrupted(entry) }
                            .accessibilityHint("Keep \(entry.meeting.title) past 30 days")
                            .disabled(store.busy || store.currentID != nil)
                    }
                    #endif
                    Button("Discard · \(entry.meeting.title)", role: .destructive) {
                        removing = entry
                    }
                    .disabled(store.busy || store.currentID != nil)
                }
            }
        }
        .confirmationDialog("Discard this interrupted recording?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { entry in
            Button("Discard audio", role: .destructive) { store.discardInterrupted(entry) }
        } message: { entry in
            Text("The unfinished audio for “\(entry.meeting.title)” will be removed from this device. This cannot be undone.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }
}
