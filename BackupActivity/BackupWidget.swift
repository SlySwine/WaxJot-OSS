import ActivityKit
import SwiftUI
import WidgetKit

private typealias BackupContext = ActivityViewContext<WaxJotBackupAttributes>

private extension ActivityViewContext where Attributes == WaxJotBackupAttributes {
    var accent: Color {
        let rgb = state.accentRGB
        return Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var status: LocalizedStringKey {
        switch state.phase {
        #if WAXJOT_WATCH_INTENT
        case .watchTrial: return isStale ? "Watch test window ended" : "Apple Watch microphone test"
        #endif
        case _ where isStale: return "Check the microphone in WaxJot"
        case .preparing: return "Preparing iPhone microphone"
        case .noSignal: return "No sound detected. Check the iPhone microphone."
        case .standby: return "iPhone microphone on standby"
        case .recording: return "Recording on iPhone"
        case .paused: return "Recording paused"
        }
    }

    var symbol: String {
        switch state.phase {
        #if WAXJOT_WATCH_INTENT
        case .watchTrial: return isStale ? "clock" : "applewatch"
        #endif
        case _ where isStale: return "exclamationmark.triangle.fill"
        case .preparing: return "hourglass"
        case .noSignal: return "exclamationmark.triangle.fill"
        case .standby: return "clock.fill"
        case .recording: return "mic.fill"
        case .paused: return "pause.fill"
        }
    }
}

@main
struct WaxJotBackupWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WaxJotBackupAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: context.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(context.accent)
                    .frame(width: 44, height: 44)
                    .background(context.accent.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("WaxJot").font(.subheadline.weight(.medium)).foregroundStyle(context.accent)
                    Text(context.status).font(.headline).foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .activityBackgroundTint(Color(white: 0.08))
            .activitySystemActionForegroundColor(context.accent)
            .accessibilityElement(children: .combine)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("WaxJot").font(.headline).foregroundStyle(context.accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.symbol).foregroundStyle(context.accent).accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.status).font(.headline)
                }
            } compactLeading: {
                Image(systemName: compactSymbol(context)).foregroundStyle(context.accent).accessibilityLabel("WaxJot")
            } compactTrailing: {
                compactLabel(context)
            } minimal: {
                indicator(context)
            }
            .keylineTint(context.accent)
        }
    }

    // The Watch Smart Stack combines these two compact views by default.
    private func compactSymbol(_ context: BackupContext) -> String {
        #if WAXJOT_WATCH_INTENT
        if context.state.phase == .watchTrial { return "applewatch" }
        #endif
        return "waveform"
    }

    @ViewBuilder
    private func compactLabel(_ context: BackupContext) -> some View {
        #if WAXJOT_WATCH_INTENT
        if context.state.phase == .watchTrial {
            Text(context.isStale ? "Ended" : "Test")
                .font(.caption2.weight(.semibold)).foregroundStyle(context.accent)
                .accessibilityLabel(context.status)
        } else {
            indicator(context)
        }
        #else
        indicator(context)
        #endif
    }

    private func indicator(_ context: BackupContext) -> some View {
        Image(systemName: context.symbol).foregroundStyle(context.accent).accessibilityLabel(context.status)
    }
}
