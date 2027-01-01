import SwiftUI

@main
struct WaxJotApp: App {
    #if os(watchOS)
    @StateObject private var store = RecorderStore()
    @Environment(\.scenePhase) private var phase
    #elseif DEBUG
    @State private var pairing = ProcessInfo.processInfo.arguments.contains("-WaxJotPairSite")
    #endif

    init() {
        #if os(watchOS) && WAXJOT_DELAY_LAB && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
        WatchDelayLab.observe(.appInit)
        #endif
        _ = Reminders.shared
        #if os(iOS)
        _ = MeetingPrivacyCover.shared
        PhoneRuntime.register()
        #if WAXJOT_DELAY_LAB
        DelayedWatchTrial.register()
        #endif
        // A Watch transfer can relaunch the phone without creating a scene.
        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains("-WaxJotPairSite") { _ = PhoneRuntime.store }
        #else
        _ = PhoneRuntime.store
        #endif
        #endif
    }

    var body: some Scene {
        #if os(watchOS)
        let recorder = store
        WindowGroup {
            let accent = store.accent.readable.color
            WaxJotWatchView()
                .onOpenURL { url in store.handleDial(url) }
                .environmentObject(store)
                .environment(\.waxAccent, accent)
                .tint(accent)
                .onAppear { store.setActive(phase == .active) }
                .onChange(of: phase) { _, value in store.setActive(value == .active) }
        }
        .backgroundTask(.appRefresh(WatchPreparation.identifier)) {
            #if WAXJOT_DELAY_LAB && WAXJOT_LOCAL_REFRESH && WAXJOT_WATCH_INTENT
            WatchDelayLab.observe(.refreshDispatched)
            #endif
            await recorder.handlePreparationWake(refresh: true)
        }
        .backgroundTask(.watchConnectivity) {
            await recorder.handlePreparationWake(refresh: false)
        }
        #else
        WindowGroup {
            #if DEBUG
            if pairing {
                // No recorder, library access, automatic work or scheduled
                // starts during a one-time developer pairing launch.
                SitePairingView { pairing = false }
                    .tint(WaxAccent.load().readable.color)
                    .preferredColorScheme(.dark)
            } else {
                PhoneRoot()
            }
            #else
            PhoneRoot()
            #endif
        }
        #endif
    }
}

#if os(iOS)
private struct PhoneRoot: View {
    @StateObject private var store = PhoneRuntime.store
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let accent = store.accent.readable.color
        WaxJotPhoneView()
            .environmentObject(store)
            .environment(\.waxAccent, accent)
            .tint(accent)
            .onAppear {
                store.setActive(phase == .active)
                #if WAXJOT_DELAY_LAB
                DelayedWatchTrial.startFromTestLaunch()
                #elseif WAXJOT_TIMING_LAB
                WatchAlertCheck.startFromTestLaunch()
                #endif
            }
            .onChange(of: phase) { _, value in store.setActive(value == .active) }
    }
}
#endif

extension WaxAccent {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

extension EnvironmentValues {
    @Entry var waxAccent = WaxAccent(saved: nil).color
}
