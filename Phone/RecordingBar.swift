import SwiftUI

extension RecorderStore {
    var phoneRecordingLabel: String {
        missingBackupSignal && !paused ? "No sound from iPhone" : microphoneStatus.localLabel
    }
}

struct RecordingBar: View {
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var store: RecorderStore

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 11))
        layout {
            HStack(spacing: 9) {
                Image(systemName: store.paused ? "pause.circle.fill" : (store.missingBackupSignal ? "mic.slash.fill" : "waveform"))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if store.currentID != nil {
                        Text(store.phoneRecordingLabel)
                            .accessibilityIdentifier("phoneRecordingStatus")
                        Text(WaxUI.clock(store.elapsed))
                            .font(.title3.bold().monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.68)
                    }
                    if let other = store.microphoneStatus.peerLabel {
                        Text(store.stoppingPeer ? "Waiting for Watch to stop" : other)
                            .fontWeight(.semibold)
                    }
                }
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            HStack(spacing: 12) {
                if store.currentID != nil {
                    if let end = store.endTime {
                        Button("+15m") { store.extend() }
                            .font(.subheadline.bold())
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("Extend by 15 minutes")
                            .accessibilityHint("Scheduled end at \(WaxUI.time(end))")
                    }
                    Button { store.togglePause() } label: {
                        control(store.paused ? "play.fill" : "pause.fill", .white)
                    }
                    .accessibilityLabel(store.paused ? "Resume" : "Pause")
                }
                Button { store.stop() } label: { control("stop.fill", accent) }
                    .accessibilityLabel(store.currentID == nil ? "Stop on Watch" : "Stop and save")
            }
        }
        .disabled(store.busy)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 24))
    }

    private func control(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: 44, height: 44)
            .background(color, in: Circle())
    }
}
