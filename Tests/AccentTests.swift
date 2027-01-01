import Foundation
import Testing
@testable import WaxJotCore

@Test func accentAndHomeScreenAlwaysShareTheSameChoice() {
    #expect(WaxAccent.presets.map(\.name) == ["Orange", "Gold", "Pink", "Red", "Green", "Blue", "Purple", "Teal"])
    #expect(Set(WaxAccent.presets.map(\.rgb)).count == 8)
    #expect(WaxAccent(saved: nil).name == "Orange")
    #expect(WaxAccent(iconName: nil).name == "Orange")
    for color in WaxAccent.presets {
        #expect(WaxAccent(iconName: color.iconName) == color)
        #expect(color.readable == color)
    }
    #expect(WaxAccent(iconName: "unknown").name == "Orange")
}

@Test func customColorsSurviveRelaunchIncludingPureBlack() throws {
    let suite = "WaxJot.tests." + UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    for choice in [0x48DDD2, 0x100020, 0x000000, 0xFFFFFF] {
        WaxAccent(saved: choice).save(to: store)
        let reopened = try #require(UserDefaults(suiteName: suite))
        let restored = WaxAccent.load(from: reopened)
        #expect(restored.rgb == choice)
        #expect(restored.readable.luminance >= 0.30)
    }
    #expect(WaxAccent(saved: 0x1000000).name == "Orange")
    #expect(WaxAccent(saved: 0x48DDD2).readable.rgb == 0x48DDD2)
}

@Test func launchDoesNotEraseTheConfirmedColorWhenUIKitReturnsNilOrThePreviousIcon() throws {
    let suite = "WaxJot.phone.tests." + UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    #expect(WaxAccent.restoredPhoneColor(iconName: "WaxTeal", from: store).name == "Teal")
    #expect(WaxAccent.restoredPhoneColor(iconName: nil, from: store).name == "Orange")
    for choice in WaxAccent.presets {
        choice.save(to: store)
        #expect(WaxAccent.restoredPhoneColor(iconName: nil, from: store) == choice)
        #expect(WaxAccent.restoredPhoneColor(iconName: "WaxGold", from: store) == choice)
    }
    store.set(0x1000000, forKey: WaxAccent.preferenceKey)
    #expect(WaxAccent.restoredPhoneColor(iconName: "WaxGreen", from: store).name == "Green")
}
