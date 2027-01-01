import SwiftUI

struct AstraUsageView: View {
    let service: VoiceService
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.waxAccent) private var accent

    private var usage: AstraUsage { AstraUsage.current(store.index.astraUsage) }

    private func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }

    var body: some View {
        let meter = usage
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("API audio sent or attempted").font(.subheadline).foregroundStyle(.secondary)
                    Text(duration(meter.seconds))
                        .font(.system(.largeTitle, design: .rounded).bold())
                        .monospacedDigit().foregroundStyle(accent)
                    if let limit = store.processingSetup?.automaticAstraHours {
                        let total = Double(limit) * 3600
                        ProgressView(value: min(1, meter.seconds / total))
                            .accessibilityLabel("Automatic audio limit")
                        Text("\(duration(max(0, total - meter.seconds))) left before manual review")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                NavigationLink {
                    ProcessingCosts(service: service, includeNotes: false, audioOnly: true)
                } label: {
                    Label("Estimate monthly usage", systemImage: "chart.bar")
                }
            } header: {
                Text("This iPhone · Current month")
            } footer: {
                Text("Astra and GPT-Transcribe both count here. Retries count again. Usage resets on the first of each month at midnight UTC. Deleting a meeting won’t reset it.")
            }
            Section {
                LabeledContent("Sections with usage", value: "\(meter.reported) of \(meter.attempts)")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Sections with usage")
                    .accessibilityValue("\(meter.reported) of \(meter.attempts)")
                    .accessibilityIdentifier("astraSections")
                if meter.reported > 0 {
                    LabeledContent("Input tokens", value: meter.input.formatted())
                    LabeledContent("Output tokens", value: meter.output.formatted())
                }
                if meter.attempts > meter.reported {
                    Label("Some sections have no usage report. They may still be billed.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Reported by OpenAI")
            } footer: {
                Text("Only Astra supplies token counts here. GPT-Transcribe contributes audio time. Notes, questions and other apps are excluded.")
            }
            Section {
                Link("View API usage", destination: URL(string: "https://platform.openai.com/settings/organization/usage")!)
                Link("View API credit grants", destination: URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!)
            } footer: {
                Text("Check your API organization for charges and available credits. WaxJot can’t see your account balance.")
            }
        }
        .navigationTitle("API audio usage")
        .navigationBarTitleDisplayMode(.inline)
    }
}
