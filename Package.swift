// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Cryo",
    platforms: [.macOS("14.2")], // Core Audio process taps arrived in 14.2
    dependencies: [
        // Only the speech and diarization parts: no text-to-speech, no text normalization engine.
        .package(url: "https://github.com/FluidInference/FluidAudio", from: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        .executableTarget(
            name: "Cryo",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
