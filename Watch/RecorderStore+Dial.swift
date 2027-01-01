import Foundation
import WidgetKit

extension RecorderStore {
    /// A face may still display an older snapshot after a recording ends.
    /// Only the exact displayed command may run. An old Stop can never start.
    func handleDial(_ url: URL) {
        guard !busy else { return }
        guard url != WaxJotDial.launcher, let dial = WaxJotDial.read(),
              dial.practice == practice else {
            refreshDial(reloadIfUnchanged: true)
            return
        }
        // A cached deadline can outlive the scheduled session. The pending
        // Start is valid only in the *saved idle* snapshot for that run.
        let afterEnd = !dial.recording && dial.scheduledEnd == nil &&
            dial.afterEndURL == url && armedPreset == nil
        guard dial.url == url || afterEnd else {
            refreshDial(reloadIfUnchanged: true)
            return
        }
        if dial.recording {
            guard currentID == dial.sessionID else { return }
            stop()
        } else {
            // Invalidate before requesting the microphone, even if permission fails.
            guard currentID == nil, dial.scheduledEnd == nil,
                  publishDial(forceNewToken: true) else { return }
            start()
        }
    }

    func refreshDial(completed: (id: UUID, end: Date)? = nil, reloadIfUnchanged: Bool = false) {
        _ = publishDial(forceNewToken: false, completed: completed, reloadIfUnchanged: reloadIfUnchanged)
    }

    private func publishDial(forceNewToken: Bool, completed: (id: UUID, end: Date)? = nil,
                             reloadIfUnchanged: Bool = false) -> Bool {
        guard let file = WaxJotDial.file else { return false }
        let now = Date()
        let last = WaxJotDial.read()
        let tint = accent.readable.rgb
        let deadline = currentID == nil ? nil : endTime
        if !forceNewToken, last?.accentRGB == tint, last?.matches(
            session: currentID, paused: paused, practice: practice, elapsed: elapsed, now: now,
            scheduledEnd: deadline
        ) == true {
            if reloadIfUnchanged { WidgetCenter.shared.reloadTimelines(ofKind: WaxJotDial.kind) }
            return true
        }

        // A scheduled meeting can reuse its ID after a rehearsal. Its stop URL
        // belongs to a single run, but remains usable across pause and resume.
        let token: UUID
        if !forceNewToken, let last,
           last.sessionID == currentID, last.practice == practice {
            token = last.actionID
        } else {
            token = UUID()
        }
        var dial = WaxJotDial(actionID: token, sessionID: currentID,
                             paused: paused && currentID != nil, practice: practice,
                             sampled: now, elapsed: currentID == nil ? 0 : max(0, elapsed),
                             accentRGB: tint, scheduledEnd: deadline)
        if !practice, !forceNewToken {
            if dial.timerInterval != nil {
                // An extension invalidates the earlier deadline, even though
                // both displayed Stop buttons still refer to the same run.
                let same = last?.actionID == token && last?.scheduledEnd == deadline
                dial.afterEndID = (same ? last?.afterEndID : nil) ?? UUID()
            } else if currentID == nil, let last {
                if let completed, last.sessionID == completed.id, last.scheduledEnd == completed.end,
                   case .start = last.faceAction(at: now), armedPreset == nil {
                    dial.afterEndID = last.afterEndID
                } else if last.actionID == token && !last.recording {
                    dial.afterEndID = last.afterEndID
                }
            }
        }
        do {
            try JSONEncoder().encode(dial).write(to: file, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: WaxJotDial.kind)
            return true
        } catch {
            return false
        }
    }
}
