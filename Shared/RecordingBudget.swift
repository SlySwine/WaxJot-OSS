import Foundation

/// Disk estimate only. Runtime also depends on the active microphone and battery.
/// 9 kB/s leaves headroom above 64 kbps, ADTS framing and encoder variation.
struct RecordingBudget {
    private static let reserve: Int64 = 24_000_000
    private static let bytesPerSecond = 9_000.0
    let available: Int64?

    var seconds: TimeInterval? {
        available.map { Double(max(0, max(0, $0) - Self.reserve)) / Self.bytesPerSecond }
    }

    var canBegin: Bool { fits(120) }
    var mustFinish: Bool { available.map { $0 <= Self.reserve } ?? false }
    var shortOnSpace: Bool { !fits(10 * 60) }
    func fits(_ duration: TimeInterval) -> Bool {
        seconds.map { duration <= $0 } ?? true
    }

    static func current(at folder: URL) -> Self {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return Self(available: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value)
    }

    var formatted: String {
        guard let available else { return "Unavailable" }
        return ByteCountFormatter.string(fromByteCount: max(0, available), countStyle: .file)
    }
}
