import Foundation

/// An opaque sRGB setting. Store the exact selection even when a control needs more contrast.
struct WaxAccent: Equatable, Identifiable, Sendable {
    let rgb: Int
    var id: Int { rgb }
    static let preferenceKey = "accentRGB"
    private static let palette: [(String, Int)] = [
        ("Orange", 0xFF662E), ("Gold", 0xFFDA5C), ("Pink", 0xFF86C2), ("Red", 0xFF6872), ("Green", 0x69E297),
        ("Blue", 0x72B8FF), ("Purple", 0xC397FF), ("Teal", 0x48DDD2)
    ]
    static var presets: [WaxAccent] { palette.map { Self(saved: $0.1) } }
    var name: String { Self.palette.first(where: { $0.1 == rgb })?.0 ?? "Custom" }
    /// UIKit uses nil to restore the primary icon.
    var iconName: String? {
        guard let color = Self.palette.dropFirst().first(where: { $0.1 == rgb }) else { return nil }
        return "Wax" + color.0
    }

    init(iconName: String?) {
        self = Self.presets.first { $0.iconName == iconName } ?? Self(saved: nil)
    }

    init(saved: Int?) {
        if let saved, (0...0xFFFFFF).contains(saved) {
            rgb = saved
        } else {
            rgb = Self.palette[0].1
        }
    }

    static func load(from storage: UserDefaults = .standard) -> Self {
        Self(saved: storage.object(forKey: preferenceKey) as? Int)
    }

    /// UIKit can report nil early in a cold launch. A confirmed selection
    /// takes precedence over that transient primary-icon value. If the app
    /// was interrupted before its first save, recover a bundled alternate.
    static func restoredPhoneColor(iconName: String?, from storage: UserDefaults = .standard) -> Self {
        if let saved = storage.object(forKey: preferenceKey) as? Int,
           let confirmed = presets.first(where: { $0.rgb == saved }) { return confirmed }
        return Self(iconName: iconName)
    }

    func save(to storage: UserDefaults = .standard) {
        storage.set(rgb, forKey: Self.preferenceKey)
    }

    var red: Double { Double((rgb >> 16) & 255) / 255 }
    var green: Double { Double((rgb >> 8) & 255) / 255 }
    var blue: Double { Double(rgb & 255) / 255 }

    init(red: Double, green: Double, blue: Double) {
        func channel(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        rgb = channel(red) << 16 | channel(green) << 8 | channel(blue)
    }

    var luminance: Double {
        func linear(_ x: Double) -> Double {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Preserve the picked hue on dark panels. Only lighten if contrast is too low.
    var readable: Self {
        guard luminance < 0.30 else { return self }
        var lower = 0.0, upper = 1.0
        var result = Self(saved: 0xFFFFFF)
        for _ in 0..<10 {
            let mix = (lower + upper) / 2
            let candidate = Self(red: red + (1 - red) * mix, green: green + (1 - green) * mix,
                                 blue: blue + (1 - blue) * mix)
            if candidate.luminance < 0.30 {
                lower = mix
            } else {
                result = candidate
                upper = mix
            }
        }
        return result
    }
}
