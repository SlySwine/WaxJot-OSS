// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WaxJotWhisper",
    platforms: [.iOS("26.0"), .macOS(.v14)],
    products: [.library(name: "WaxJotWhisper", targets: ["WaxJotWhisper"])],
    targets: [
        // The upstream v1.9.6 release points to build b5907 for Apple binaries.
        // https://github.com/ggml-org/whisper.cpp/releases/tag/v1.9.6
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
            checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
        ),
        .target(
            name: "WaxJotWhisper",
            dependencies: ["whisper"],
            resources: [.copy("Notices.txt")]
        ),
        .testTarget(name: "WaxJotWhisperTests", dependencies: ["WaxJotWhisper"])
    ]
)
