import SwiftUI
import WidgetKit

private struct DialEntry: TimelineEntry {
    let date: Date
    let dial: WaxJotDial?
    var action: WaxJotDial.FaceAction { dial?.faceAction(at: date) ?? .check }
}

private struct DialProvider: TimelineProvider {
    func placeholder(in context: Context) -> DialEntry {
        DialEntry(date: .now, dial: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (DialEntry) -> Void) {
        completion(DialEntry(date: .now, dial: WaxJotDial.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DialEntry>) -> Void) {
        let entry = DialEntry(date: .now, dial: WaxJotDial.read())
        // Give WidgetKit the deadline up front. The app may be suspended
        // between closing the file and publishing an idle snapshot.
        var entries = [entry]
        if let dial = entry.dial, let end = dial.scheduledEnd, !dial.hasElapsed(at: entry.date) {
            entries.append(DialEntry(date: end, dial: dial))
        }
        // Request the actual idle snapshot once at the deadline. The
        // prebuilt entry also works if watchOS defers that refresh.
        completion(Timeline(entries: entries, policy: entries.count > 1 ? .atEnd : .never))
    }
}

private struct DialFace: View {
    let entry: DialEntry
    @Environment(\.widgetRenderingMode) private var mode

    private var label: String {
        guard let dial = entry.dial else { return "Open WaxJot" }
        switch entry.action {
        case .check: return "Scheduled time ended. Open WaxJot to check."
        case .start: return dial.practice ? "Start practice without audio" : "Start recording"
        case .stop:
            if dial.practice { return "Stop practice" }
            return dial.paused ? "Stop paused recording" : "Stop recording"
        }
    }

    var body: some View {
        GeometryReader { frame in
            let side = min(frame.size.width, frame.size.height)
            ZStack {
                Circle().fill(mode == .fullColor ? Color.waxDisc : Color.white.opacity(0.13))
                if let dial = entry.dial, entry.action == .check {
                    Image(systemName: "clock")
                        .font(.system(size: side * 0.48, weight: .medium))
                        .foregroundStyle(dial.displayColor)
                        .widgetAccentable()
                } else if let dial = entry.dial, case .stop = entry.action {
                    let accent = dial.displayColor
                    Circle()
                        .strokeBorder(accent, lineWidth: side * 0.032)
                        .widgetAccentable()
                    VStack(spacing: side * 0.032) {
                        RoundedRectangle(cornerRadius: side * 0.052)
                            .fill(accent)
                            .frame(width: side * 0.275, height: side * 0.275)
                            .widgetAccentable()
                        Group {
                            if dial.paused {
                                Text(WaxJotDial.timer(dial.elapsed))
                            } else if let interval = dial.timerInterval {
                                Text(timerInterval: interval, pauseTime: interval.upperBound, countsDown: false)
                            } else if dial.scheduledEnd == nil {
                                Text(dial.timerStart, style: .timer)
                            }
                        }
                        .font(.system(size: side * 0.22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.58)
                        .frame(width: side * 0.78)
                    }
                    if dial.paused {
                        Image(systemName: "pause.fill")
                            .font(.system(size: side * 0.16, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(y: -side * 0.15)
                    }
                } else {
                    WaxJotWave()
                        .fill(entry.dial?.displayColor ?? .white)
                        .frame(width: side * 0.46, height: side * 0.435)
                        .widgetAccentable()
                    if let dial = entry.dial, dial.practice {
                        Circle().strokeBorder(dial.displayColor, style: StrokeStyle(
                            lineWidth: side * 0.032, dash: [side * 0.1, side * 0.07]
                        ))
                    }
                }
            }
            .foregroundStyle(.white)
            .frame(width: frame.size.width, height: frame.size.height)
        }
        .containerBackground(.clear, for: .widget)
        .widgetURL(entry.action.url)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

@main
struct WaxJotComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WaxJotDial.kind, provider: DialProvider()) { entry in
            DialFace(entry: entry)
        }
        .configurationDisplayName("WaxJot")
        .description("Record from your wrist. Tap the square to stop.")
        .supportedFamilies([.accessoryCircular])
        .contentMarginsDisabled()
    }
}
