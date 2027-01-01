import AVFAudio
import SwiftUI
import UIKit

/// Only the visible final countdown needs the screen. Locking the phone or
/// leaving the app immediately returns control of the idle timer to iOS.
struct StandbyBanner: View {
    let preset: Preset
    @Environment(\.scenePhase) private var phase
    @Environment(\.waxAccent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var store: RecorderStore
    @State private var restoredTimerNeeded = false
    private var allowed: Bool { AVAudioApplication.shared.recordPermission == .granted }
    private var prepared: Bool {
        store.armedPreset?.id == preset.id && store.armedPreset?.revision == preset.revision
    }
    private var needsScreen: Bool { phase == .active && allowed && store.armedPreset == nil }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if !typeSize.isAccessibilitySize {
                Image(systemName: allowed ? "timer" : "mic.slash")
                    .foregroundStyle(accent).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(preset.title).font(.headline).lineLimit(2)
                if prepared {
                    Text("Ready for \(preset.start.formatted(date: Calendar.current.isDateInToday(preset.start) ? .omitted : .abbreviated, time: .shortened))")
                        .font(.subheadline.weight(.medium)).foregroundStyle(accent)
                    Text(preset.reserveOnSave == true
                         ? "You can lock your iPhone. Keep it charging for long waits."
                         : "You can lock your iPhone.").font(.subheadline)
                } else if allowed {
                    layout {
                        Text("iPhone starts in")
                        Text(timerInterval: preset.standbyStart...preset.start, countsDown: true)
                            .monospacedDigit().foregroundStyle(accent).fixedSize()
                    }.font(.subheadline)
                    Text("Keep WaxJot open.").font(.footnote).foregroundStyle(WaxUI.muted)
                } else {
                    Text("iPhone microphone access needed.").font(.subheadline)
                    MicrophoneAccess().font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel") {
                store.cancel(preset)
            }
            .frame(minHeight: 44)
            .accessibilityLabel("Cancel scheduled recording")
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
        .background(WaxUI.panel, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .onChange(of: needsScreen, initial: true) { _, value in setDisplay(awake: value) }
        .onDisappear { setDisplay(awake: false) }
    }

    private func setDisplay(awake: Bool) {
        if awake, !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
            restoredTimerNeeded = true
        } else if !awake, restoredTimerNeeded {
            UIApplication.shared.isIdleTimerDisabled = false
            restoredTimerNeeded = false
        }
    }
}
