import Foundation

/// The original positional fields keep their wire names. Optional fields let
/// older installations continue to decode messages and queued transfers.
enum PeerEvent: Codable, Sendable {
    case start(UUID, Date, Date?, revision: Date? = nil)
    case stop(UUID)
    case pause(UUID, Bool, Date, generation: UUID? = nil)
    case pauseState(UUID, Bool, sent: Date? = Date(), response: Date? = nil)
    case state(UUID, Bool, Date? = nil, terminal: Bool? = nil)
    case preset(Preset)
    case accepted(UUID, Date)
    /// A bare false includes reconnects and missing status. Only a Watch
    /// recorder failure can unlock an explicitly authorized iPhone backup.
    case prepared(UUID, Date, Bool, Date, failure: WatchStandbyFailure? = nil)
    /// A durable copy of a real Watch decision, never a generic status.
    /// nil is recovery. A delayed delivery cannot authorize a new timer.
    case standbyUpdate(UUID, Date, Date, WatchStandbyFailure?)
    case receipt(UUID)
    case extend(UUID, Date, sent: Date? = Date())
    case remove(UUID)

    /// When a sleeping device wakes after the start time, apply a valid
    /// revocation before promoting its timer or announcing a peer Start.
    func revokesStandby(_ held: Preset) -> Bool {
        switch self {
        case .stop(let id), .remove(let id):
            return id == held.id
        case .preset(let replacement):
            return replacement.id == held.id && replacement.revision > held.revision &&
                !replacement.keepsReservation(of: held)
        default:
            return false
        }
    }

    var replayable: Bool {
        switch self {
        case .stop, .receipt, .remove, .preset, .accepted, .standbyUpdate:
            return true
        case .state(_, let recording, _, let terminal):
            // A refusal to open the mic isn't a durable Stop acknowledgement.
            return !recording && terminal != false
        case .start, .pause, .pauseState, .extend, .prepared:
            return false
        }
    }
}

struct PeerControl {
    /// The obligation to send a Stop is independent of the current status label.
    /// The other device may still have a scheduled Start on its own clock.
    var coordinatedID: UUID?
    private var latestActive: Date?
    private var closed: Set<UUID> = []
    private var seenStarts: [UUID: Date] = [:]

    func isClosed(_ id: UUID) -> Bool { closed.contains(id) }
    mutating func close(_ id: UUID) { closed.insert(id) }

    /// Remember rejected deliveries too. Replaying a refused request when
    /// the app becomes active must not turn a microphone on.
    mutating func claimStart(_ id: UUID, sent: Date, now: Date) -> Bool {
        guard (-3...8).contains(now.timeIntervalSince(sent)) else { return false }
        seenStarts = seenStarts.filter { now.timeIntervalSince($0.value) <= 8 }
        guard seenStarts[id].map({ sent > $0 }) ?? true else { return false }
        seenStarts[id] = sent
        return true
    }

    mutating func acceptActive(_ id: UUID, sent: Date?, now: Date) -> Bool {
        guard !isClosed(id), let sent, (-3...10).contains(now.timeIntervalSince(sent)),
              latestActive.map({ sent > $0 || $0.timeIntervalSince(now) > 3 }) ?? true else { return false }
        latestActive = sent
        return true
    }

    func acceptsStart(_ id: UUID, sent: Date, end: Date?, revision: Date?,
                      now: Date, index: LibraryIndex, dual: Bool) -> Bool {
        guard !isClosed(id), end != nil || dual,
              Admission.acceptsCompanion(id: id, sent: sent, end: end, now: now, index: index)
        else { return false }
        if let revision {
            return index.presets.contains { $0.id == id && $0.revision == revision }
        }
        return true
    }

    func owesStop(_ id: UUID, other: UUID?, requested: Bool) -> Bool {
        coordinatedID == id || other == id || requested
    }
}

/// Pause is always the safe direction. Resume must refer to the particular
/// pause still in effect. Wall clocks can differ between a Watch and iPhone.
struct PeerPause {
    private var generation: UUID?
    private(set) var awaiting: Date?
    private var lastRequest: Date?
    private var lastFeedback: Date?

    mutating func localChange(paused: Bool, at stamp: Date) -> UUID? {
        let token = paused ? UUID() : generation
        generation = paused ? token : nil
        lastRequest = stamp
        awaiting = stamp
        return token
    }

    mutating func abandonReply(_ stamp: Date) {
        if awaiting == stamp { awaiting = nil }
    }

    func permitsResume(_ token: UUID?, active: Bool) -> Bool {
        active && token != nil && token == generation
    }

    mutating func appliedRemoteChange(paused: Bool, generation token: UUID?) {
        generation = paused ? token : nil
        awaiting = nil
        lastRequest = nil
    }

    mutating func acceptFeedback(sent: Date?, response: Date?, now: Date) -> Bool {
        if let awaiting, response != awaiting { return false }
        if let response, response != lastRequest { return false }
        if let sent {
            guard (-3...10).contains(now.timeIntervalSince(sent)),
                  lastFeedback.map({ sent > $0 }) ?? true else { return false }
            lastFeedback = sent
        } else if lastFeedback != nil {
            return false
        }
        awaiting = nil
        return true
    }
}
