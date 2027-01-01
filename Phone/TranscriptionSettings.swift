import SwiftUI

struct TranscriptionSettings: View {
    @EnvironmentObject private var store: RecorderStore
    @ObservedObject private var whisper = WhisperModelManager.shared
    @State private var confirmRemoval = false
    @State private var confirmDownload = false

    // A presented Form can retain its original tint. Read the live setting
    // and refresh only the native menu controls when the color changes.
    private var accent: Color { store.accent.readable.color }

    private var needsWhisper: Bool {
        store.language == "auto" || store.language.hasPrefix("bs")
    }

    var body: some View {
        Section {
            Picker("Language", selection: $store.language) {
                Text("Automatic · Mixed").tag("auto")
                Text("English (US)").tag("en-US")
                Text("English (UK)").tag("en-GB")
                Text("English (Australia)").tag("en-AU")
                Text("English (Canada)").tag("en-CA")
                Text("English (India)").tag("en-IN")
                Text("Español (España)").tag("es-ES")
                Text("Español (México)").tag("es-MX")
                Text("Bosanski").tag("bs-BA")
            }
            .tint(accent)
            .id("language.\(store.accent.id)")
            .disabled(store.currentID != nil || store.busy)
            if !needsWhisper && whisper.installed {
                Picker("Transcriber", selection: $store.preferWhisper) {
                    Text("Apple first").tag(false)
                    Text("Whisper").tag(true)
                }
                .tint(accent)
                .id("transcriber.\(store.accent.id)")
            }
            LabeledContent("Notes", value: "English")
        } header: {
            Text("Transcription")
        } footer: {
            Text(needsWhisper
                 ? "Bosnian and automatic detection use Whisper. Mixed mode checks the language in short sections. It can miss fast switches."
                 : "Apple speech runs on this iPhone and may download a language pack. If it can’t transcribe, WaxJot can try an installed copy of Whisper.")
        }

        Section {
            if whisper.installed {
                Label("Whisper Turbo installed", systemImage: "checkmark.circle")
                Button("Remove model", role: .destructive) { confirmRemoval = true }
                    .confirmationDialog("Remove the Whisper model?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button("Remove model", role: .destructive) {
                            whisper.remove()
                            if !whisper.installed { store.preferWhisper = false }
                        }
                    } message: { Text("Your transcripts, notes and pending jobs won’t be removed.") }
            } else if let progress = whisper.progress {
                ProgressView(value: progress) {
                    Text(progress < 1 ? "Downloading Whisper" : "Verifying model")
                } currentValueLabel: {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                }
                Button("Cancel download", action: whisper.cancel)
            } else {
                Button {
                    confirmDownload = true
                } label: {
                    Label("Download Whisper · 574 MB", systemImage: "arrow.down.circle")
                }
                .confirmationDialog("Download Whisper Turbo?", isPresented: $confirmDownload, titleVisibility: .visible) {
                    Button("Download 574 MB", action: whisper.download)
                } message: {
                    Text("WaxJot will contact Hugging Face for the model. No meeting data is sent. Keep the app open and use Wi-Fi to avoid mobile data charges.")
                }
            }
            if let error = whisper.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(accent)
            }
        } header: {
            Text("Offline language model")
        } footer: {
            Text("Whisper runs on iPhone. Keep WaxJot open until transcription finishes. If it fails, choose Transcribe again in the meeting menu. Audio expires after 30 days unless you choose Keep audio.")
        }
    }
}
