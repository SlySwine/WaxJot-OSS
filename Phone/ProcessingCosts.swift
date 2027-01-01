import SwiftUI

struct ProcessingCosts: View {
    @Environment(\.waxAccent) private var accent
    @State private var hours = 8.0
    @State private var days = 22
    @State private var includeNotes: Bool
    let service: VoiceService
    let audioOnly: Bool

    init(service: VoiceService, includeNotes: Bool, audioOnly: Bool = false) {
        self.audioOnly = audioOnly
        self.service = service
        _includeNotes = State(initialValue: includeNotes && !audioOnly)
    }
    private var monthly: Double { hours * Double(days) }
    private var notes: Double { includeNotes ? monthly * (15_000 * 8 + 1_000 * 40) / 1_000_000 : 0 }
    private func amount(_ n: Double) -> String {
        n.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(monthly.formatted()) hours per month").font(.title3.bold())
                    HStack {
                        Text("Hours per day")
                        Spacer()
                        Text(hours.formatted()).foregroundStyle(accent).monospacedDigit()
                    }
                    Slider(value: $hours, in: 0.5...24, step: 0.5) { Text("Hours per day") }
                        .accessibilityValue("\(hours.formatted()) hours")
                }.padding(.vertical, 6)
                Stepper("Days per month · \(days)", value: $days, in: 1...31)
                if !audioOnly {
                    Toggle("Include Astra notes via API", isOn: $includeNotes)
                }
            } footer: {
                Text("One selected recording per meeting. This calculator doesn’t change your settings or check your balance.")
            }
            Section {
                if !audioOnly || service == .transcribe { estimate(.transcribe) }
                if !audioOnly || service == .astra { estimate(.astra) }
            } header: {
                Text("Estimated API use in US dollars")
            } footer: {
                Text("The bar compares the estimate with $100. Eligible subscriptions require activation. The first grant may be smaller. Paid credits can be used after grants run out.")
            }
            Section {
                if !audioOnly || service == .transcribe { LabeledContent("GPT-Transcribe", value: "$0.27 / hr") }
                if !audioOnly || service == .astra { LabeledContent("Astra audio", value: "≈ $1.24 / hr") }
                if includeNotes { LabeledContent("Astra notes", value: "≈ $0.16 / hr") }
                Link("OpenAI pricing", destination: URL(string: "https://developers.openai.com/api/docs/pricing")!)
                Link("Check credit eligibility", destination: URL(string: "https://developers.openai.com/api/docs/guides/chatgpt-api-credits")!)
            } footer: {
                if audioOnly && service == .transcribe {
                    Text("GPT-Transcribe uses the December 2026 rate of $0.0045 per minute. Retries can add to the total. ChatGPT plan usage is separate.")
                } else {
                    Text("December 2026 example using 72,000 audio tokens, 3,000 prompt tokens and 16,000 output tokens per hour for Astra. Higher reasoning or longer responses can add cost. ChatGPT plan usage is separate.")
                    if includeNotes { Text("API notes assume 15,000 input and 1,000 output tokens per hour.") }
                }
            }
        }
        .navigationTitle("Monthly estimate")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func estimate(_ route: VoiceService) -> some View {
        let total = route.approximateCost(seconds: monthly * 3600) + notes
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(route.rawValue).font(.headline)
                if route == service { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent) }
                Spacer()
                Text(amount(total)).bold().monospacedDigit()
            }
            ProgressView(value: min(1, total / 100))
            Text(total > 100 ? "\(amount(total - 100)) over $100" : "\(amount(100 - total)) below the $100 example")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, 7)
    }
}

struct PairingHelp: View {
    var body: some View {
        List {
            Section("1 · Your OpenAI account") {
                Text("Use the same email as ChatGPT. If your subscription includes API credits, claim them in ChatGPT billing and verify the grant in the linked API organization.")
                Link("About included credits", destination: URL(string: "https://developers.openai.com/api/docs/guides/chatgpt-api-credits")!)
                Link("Review API billing", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
            }
            Section("2 · Your private connection") {
                Text("Your relay is a small server that holds your project key and forwards approved requests to OpenAI. Use a server you own and trust. It must be reachable when WaxJot sends the recording.")
                Text("Set up the relay from the WaxJot project. Keep the API key on the server. Copy only its HTTPS address and WaxJot pairing code to this iPhone.")
                Text("The pairing code grants access to your relay and its API budget. Keep it private.")
            }
            Section("3 · Your choices") {
                Text("Select a transcriber and a notes service. Choose automatic processing for future recordings or confirm each meeting. Verify and save checks the relay without contacting a model.")
                Text("If your API connection is offline, retry before the recording’s 30-day deadline or choose Keep audio in the meeting.")
                Link("OpenAI data controls", destination: URL(string: "https://developers.openai.com/api/docs/guides/your-data")!)
            }
        }
        .navigationTitle("How to connect")
        .navigationBarTitleDisplayMode(.inline)
    }
}
