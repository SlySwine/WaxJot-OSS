#if !os(watchOS)
import Foundation

/// One calendar month of counters from this iPhone. No account identifier,
/// meeting identifiers, model content, credentials or per-request history.
struct AstraUsage: Codable, Equatable, Sendable {
    let month: Int
    private(set) var seconds: TimeInterval = 0
    private(set) var attempts = 0
    private(set) var reported = 0
    private(set) var input = 0
    private(set) var output = 0

    static func current(_ saved: Self?, at now: Date = Date()) -> Self {
        // Use UTC to avoid resetting the allowance twice during travel.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let month = calendar.component(.year, from: now) * 100 + calendar.component(.month, from: now)
        if let saved, saved.month >= month { return saved }
        return Self(month: month)
    }

    /// Charge time to the local counter when saving the in-flight marker.
    /// A missing response is never evidence that a request was free.
    mutating func attempted(_ duration: TimeInterval) {
        guard duration.isFinite, duration > 0 else { return }
        seconds += duration
        attempts += 1
    }

    mutating func observed(input: Int, output: Int) {
        guard reported < attempts, input >= 0, output >= 0,
              input <= Int.max - self.input, output <= Int.max - self.output else { return }
        reported += 1
        self.input += input
        self.output += output
    }

    func allowsRemaining(_ duration: TimeInterval, automatic: Bool?, limit: Int?) -> Bool {
        guard automatic == true, let limit else { return true }
        guard duration.isFinite, duration > 0, (1...744).contains(limit) else { return false }
        // Check the whole remaining recording before starting its next part.
        return seconds + duration <= Double(limit) * 3600 + 0.000_001
    }

    struct NeedsReview: LocalizedError {
        var errorDescription: String? {
            "This meeting would exceed your automatic audio limit. Review it to continue manually or delete the audio."
        }
    }
}
#endif
