import AVFAudio
import SwiftUI

/// Permission alone never schedules audio. Recheck any existing appointment
/// when permission changes, even if the scene stayed active during the prompt.
struct MicrophoneAccess: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var status = AVAudioApplication.shared.recordPermission
    @State private var asking = false

    var body: some View {
        Group {
            switch status {
            case .granted:
                LabeledContent("iPhone microphone", value: "Allowed")
            case .denied:
                Button("Review microphone permission") {
                    if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                }
            default:
                Button {
                    asking = true
                    Task {
                        let granted = await Capture.authorize(interactive: true)
                        status = AVAudioApplication.shared.recordPermission
                        asking = false
                        if granted && store.active { store.planNext() }
                    }
                } label: {
                    Label("Allow iPhone microphone", systemImage: "mic")
                }
                .disabled(asking)
                .accessibilityHint("Asks for microphone permission. Does not start recording.")
            }
        }
        .onChange(of: phase) { _, value in
            if value == .active { status = AVAudioApplication.shared.recordPermission }
        }
    }
}
