import Foundation

/// Recording feedback reflects observed microphone state. A dispatch is not a pause confirmation.
struct MicStatus {
    var device: Mic
    var session: UUID?
    var confirmed: Bool
    var paused: Bool
    var other: UUID?
    var otherPaused: Bool?
    var requested: Bool

    var peer: Mic { device == .watch ? .phone : .watch }

    var localLabel: String {
        if paused { return "\(device.rawValue) paused" }
        if !confirmed { return "Starting \(device.rawValue)…" }
        return "\(device.rawValue) recording"
    }

    var peerLabel: String? {
        let name = peer.rawValue
        guard let other else { return requested ? "Waiting for \(name)" : nil }
        if let session, other != session { return "Separate \(name) session" }
        guard let otherPaused else { return "Check \(name)" }
        return otherPaused ? "\(name) paused" : "\(name) recording"
    }
}
