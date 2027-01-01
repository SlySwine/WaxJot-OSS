import ActivityKit

/// Keep meeting identities, titles and text out of the Lock Screen payload.
struct WaxJotBackupAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Phase: String, Codable, Sendable {
            case preparing, standby, recording, paused, noSignal
            #if WAXJOT_WATCH_INTENT
            case watchTrial
            #endif
        }
        let phase: Phase
        let accentRGB: Int
    }
}
