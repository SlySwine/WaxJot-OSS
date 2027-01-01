import SwiftUI

/// Keep the policy readable before setup and offline. Only a deliberate tap
/// on an external link leaves the app. See docs/Privacy.md for the web copy.
struct WaxPrivacyView: View {
    var body: some View {
        List {
            Section("Privacy policy") {
                Text("WaxJot saves meetings on your devices. You can record and play them without an account. You choose whether OpenAI receives audio or text.")
                    .accessibilityIdentifier("privacySummary")
                Text("Audio expires on iPhone 30 days after recording unless you choose **Keep audio**. Transcripts and notes stay until you delete them.")
                    .accessibilityIdentifier("privacyRetention")
            }

            Section("How it works") {
                NavigationLink {
                    recording
                } label: {
                    Label("Recording & storage", systemImage: "waveform")
                }
                NavigationLink {
                    processing
                } label: {
                    Label("Transcription & AI", systemImage: "text.bubble")
                }
            }

            Section {
                NavigationLink {
                    deletion
                } label: {
                    Label("Delete, export & share", systemImage: "folder")
                }
                NavigationLink {
                    permissions
                } label: {
                    Label("Permissions & accounts", systemImage: "person.crop.circle")
                }
                NavigationLink {
                    requests
                } label: {
                    Label("Privacy requests", systemImage: "hand.raised")
                }
            } header: {
                Text("Your choices")
            } footer: {
                Text("December 2026 · iPhone and Apple Watch")
            }
        }
        .navigationTitle("Privacy & data")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var recording: some View {
        List {
            Section("Microphones") {
                Text("Get everyone’s permission before recording or sharing. WaxJot uses the microphone for recordings you start or schedule. Standby can reserve it before the meeting. Practice keeps the Watch microphone off.")
                Text("Your devices exchange recording commands, schedules, preferences, status and receipts. The face button and iPhone backup indicator show status without the meeting title or transcript.")
            }
            Section("Watch transfer") {
                Text("The Watch clears its copy after verification and iPhone receipt. If a repair might leave out speech, the original stays on your Watch. Offline or damaged recordings can remain there past 30 days.")
            }
            Section("iPhone library") {
                Text("The library includes audio, dates, titles, transcripts, speaker labels, private notes, tasks and drafts. WaxJot excludes the meeting folder from device backups.")
                Text("Cleanup can wait until WaxJot runs again. Interrupted recordings can have temporary repair files. **Undo Keep** restores the original 30-day deadline.")
                Text("Past bookings stay in Schedule. If you cancel, WaxJot clears the booking title on the next iPhone app launch after confirmation or the scheduled end. This leaves saved recordings intact.")
                Text("WaxJot keeps identifiers to prevent duplicate transfers and recordings. Deleting a meeting doesn’t reset monthly API usage totals. WaxJot has no ads, trackers or analytics service.")
            }
        }
        .navigationTitle("Recording & storage")
    }

    private var processing: some View {
        List {
            Section("Before sending") {
                Text("Review **Settings → Transcription & notes**. Approve each meeting separately or allow automatic processing for future meetings. Earlier recordings still need approval.")
            }
            Section("On iPhone") {
                Text("Where available, choose **On iPhone** for both settings to process locally. Language downloads can send your IP address to Apple or Hugging Face and its delivery network. The download sends no meeting content.")
                website("Apple privacy policy", "https://www.apple.com/legal/privacy/en-ww/")
                website("Hugging Face privacy policy", "https://huggingface.co/privacy")
            }
            Section("Cloud transcription") {
                Text("One microphone track goes through your private Site or relay to the OpenAI API. Only connect a server you trust. It can read requests and its host may log them. API charges may apply.")
                Text("Pairing a private Site requires a Mac and a developer build. After pairing, the Mac can stay off. If you run your own relay on a Mac instead, keep it online for processing.")
                Text("Depending on the service and account, OpenAI may keep content in monitoring logs for up to 30 days by default, with exceptions.")
                website("OpenAI API data controls", "https://developers.openai.com/api/docs/guides/your-data")
            }
            Section("Cloud notes and Ask") {
                Text("The chosen service receives transcript text, speaker labels and your question. WaxJot leaves **My notes** out of these requests.")
                Text("With a private Site, you can transcribe without signing in to ChatGPT. Notes and questions use your connected ChatGPT plan. Losing plan access won’t switch billing to the API. With your own relay, you can choose API text processing separately.")
            }
            Section("Shortcuts") {
                Text("Approving **Draft with ChatGPT** lets your shortcut read the transcript with timestamps once within five minutes. Review its actions first. **Prepare WaxJot backup** checks a scheduled recording without receiving a transcript.")
            }
        }
        .navigationTitle("Transcription & AI")
    }

    private var deletion: some View {
        List {
            Section("Remove a recording") {
                Text("Open the meeting and choose **More actions → Delete audio** to keep the written record. Choose **Delete meeting** to remove the meeting from the library.")
                Text("Check the Watch before discarding a pending transfer. It may be your only copy.")
            }
            Section("Share a copy") {
                Text("**Share meeting text** previews selected text, the title and date. A follow-up draft stays on your iPhone until you copy or share it.")
                Text("**Back up & restore** saves a readable file including original and edited transcripts, private notes and saved drafts. Use **Limit by date** to choose a smaller range. Neither export includes audio. Protect exported copies and delete them separately.")
            }
        }
        .navigationTitle("Delete, export & share")
    }

    private var permissions: some View {
        List {
            Section("Recording") {
                Text("Review microphone and notification permissions in each device’s settings. Cancel unwanted recordings in **Schedule**. Confirm that the Watch received the change.")
            }
            Section("Stop sharing") {
                Text("In **Transcription & notes**, turning off automatic processing takes effect immediately, even offline. Pending requests pause. Review and save to turn it back on. **Disconnect processing** removes a standard setup.")
                Text("A paired Site replaces the standard choices. **Pause processing** stops new requests and keeps your connection. **Forget private Site** removes the Site credential from this iPhone. Pairing again requires a Mac and a developer build.")
            }
            Section("ChatGPT account") {
                Text("OpenAI handles sign-in and receives a random ID for this installation of WaxJot. Signing in alone shares no meeting.")
                Text("WaxJot uses account identifiers and an email address when available to recognize your account and check model access. Credentials stay in the iPhone Keychain.")
                Text("In **ChatGPT account**, sign out and then forget the account to remove its saved registration. You can also revoke access in ChatGPT.")
            }
        }
        .navigationTitle("Permissions & accounts")
    }

    private var requests: some View {
        List {
            Section {
                Text("Contact the person who supplied your build. Collaborators can find the maintainer on GitHub. Keep meeting content and credentials out of issue reports.")
                website("WaxJot project on GitHub", "https://github.com/SlySwine/WaxJot-OSS")
            } header: {
                Text("WaxJot")
            } footer: {
                Text("The repository may require access.")
            }
            Section("Previously shared data") {
                Text("Deleting a meeting can’t recall earlier requests or copies. Contact the recipient or server operator. For OpenAI requests, use its Privacy Center.")
                website("OpenAI privacy policy", "https://openai.com/policies/privacy-policy/")
                website("OpenAI Privacy Center", "https://privacy.openai.com/")
            }
        }
        .navigationTitle("Privacy requests")
    }

    @ViewBuilder private func website(_ name: LocalizedStringKey, _ url: String) -> some View {
        if let destination = URL(string: url) {
            Link(destination: destination) {
                Label(name, systemImage: "arrow.up.right.square")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHint("Opens a website")
        }
    }
}
