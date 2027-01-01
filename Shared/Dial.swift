import Foundation

/// The only information shared with the face. Meeting names and audio stay in the app.
struct WaxJotDial: Codable, Equatable {
    static let kind = "WaxJotDial"
    static let launcher = URL(string: "waxjot://open")!

    let actionID: UUID
    let sessionID: UUID?
    let paused: Bool
    let practice: Bool
    let sampled: Date
    let elapsed: TimeInterval
    var accentRGB: Int? = nil
    var scheduledEnd: Date? = nil
    // A separate, single-use Start for the deadline entry. The Watch app
    // accepts it only after saving the matching run and publishing idle.
    var afterEndID: UUID? = nil

    var recording: Bool { sessionID != nil }

    var url: URL {
        URL(string: "waxjot://\(recording ? "stop" : "start")/\(actionID.uuidString)")!
    }

    var timerStart: Date { sampled.addingTimeInterval(-elapsed) }

    // WidgetKit may display an old snapshot after the recorder stops. Never
    // let the face count beyond a deadline, even before an idle reload.
    private var scheduledInterval: ClosedRange<Date>? {
        guard recording, let scheduledEnd, elapsed.isFinite, elapsed >= 0,
              scheduledEnd.timeIntervalSinceReferenceDate.isFinite,
              timerStart.timeIntervalSinceReferenceDate.isFinite, timerStart < scheduledEnd
        else { return nil }
        return timerStart...scheduledEnd
    }

    var timerInterval: ClosedRange<Date>? { paused ? nil : scheduledInterval }

    func hasElapsed(at date: Date) -> Bool {
        guard scheduledEnd != nil else { return false }
        guard let interval = scheduledInterval else { return true }
        return interval.upperBound.timeIntervalSince(date) <= 0
    }

    var afterEndURL: URL? {
        guard let afterEndID, afterEndID != actionID, !practice, !paused else { return nil }
        return URL(string: "waxjot://start/\(afterEndID.uuidString)")
    }

    enum FaceAction: Equatable {
        case start(URL), stop(URL), check

        var url: URL {
            switch self {
            case let .start(url), let .stop(url): return url
            case .check: return WaxJotDial.launcher
            }
        }
    }

    /// The icon, accessibility label and tap must all describe the same
    /// command even when WidgetKit displays a precomputed deadline entry.
    func faceAction(at date: Date) -> FaceAction {
        guard hasElapsed(at: date) else { return recording ? .stop(url) : .start(url) }
        guard scheduledInterval != nil, let afterEndURL else { return .check }
        return .start(afterEndURL)
    }

    func faceURL(at date: Date) -> URL { faceAction(at: date).url }

    /// Preserve the original clock anchor and token across unrelated store updates.
    func matches(session: UUID?, paused: Bool, practice: Bool,
                 elapsed: TimeInterval, now: Date, scheduledEnd: Date? = nil) -> Bool {
        guard self.practice == practice, self.scheduledEnd == scheduledEnd else { return false }
        guard let session else { return !recording }
        guard sessionID == session, self.paused == paused else { return false }
        if paused { return Int(self.elapsed) == Int(elapsed) }
        return abs(now.timeIntervalSince(timerStart) - elapsed) < 2
    }

    static func timer(_ elapsed: TimeInterval) -> String {
        let t = max(0, Int(elapsed))
        if t >= 3600 {
            return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
        }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    #if os(watchOS)
    static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "WaxJotGroup") as? String,
              group.hasPrefix("group."), !group.contains("$") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("dial-v1.json")
    }

    static func read() -> Self? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    #endif
}

#if os(watchOS)
import SwiftUI

/// Five centered strokes from the compact Modular face, with rounded caps.
struct WaxJotWave: Shape {
    func path(in rect: CGRect) -> Path {
        let heights: [CGFloat] = [0.37, 0.63, 1, 0.63, 0.37]
        let width = rect.width / 9
        var path = Path()
        for (i, ratio) in heights.enumerated() {
            let height = ratio * rect.height
            let bar = CGRect(x: rect.minX + CGFloat(i * 2) * width, y: rect.midY - height / 2,
                             width: width, height: height)
            path.addRoundedRect(in: bar, cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        return path
    }
}

extension Color {
    static let waxDisc = Color(red: 0.105, green: 0.108, blue: 0.12)
}

extension WaxJotDial {
    var displayColor: Color {
        let rgb = accentRGB ?? 0xFF662E
        return Color(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                     green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255, opacity: 1)
    }
}
#endif
