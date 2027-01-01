// swift-tools-version: 6.2
import PackageDescription

// Host-side tests for the portable rules shared by the iOS and watchOS apps.
let package = Package(
    name: "WaxJotCore",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "WaxJotCore", path: "Shared", exclude: ["Companion.swift", "Reminders.swift"]),
        .testTarget(name: "WaxJotCoreTests", dependencies: ["WaxJotCore"], path: "Tests")
    ]
)
