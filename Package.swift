// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "NotchMan",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NotchMan", targets: ["NotchMan"]),
        .library(name: "NotchKit", targets: ["NotchKit"]),
    ],
    dependencies: [
        // Terminal emulator for the in-notch Claude Code terminal (MIT).
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", .upToNextMinor(from: "1.20.0")),
        // On-device speech: Parakeet (speech to text) and Kokoro-82M (spoken replies) on Core ML (Apache-2.0).
        // Only the TTS trait: no diarization or prebuilt text-normalization binary.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: ["TTS"]),
    ],
    targets: [
        // SDK that every notch app imports.
        .target(name: "NotchKit"),
        // Host: notch window, hover, dock, settings.
        .target(name: "NotchEngine", dependencies: ["NotchKit", "Voice"]),
        // Talking to the notch: microphone, on-device transcription, spoken replies.
        .target(name: "Voice", dependencies: ["NotchKit", .product(name: "FluidAudio", package: "FluidAudio")]),
        // Notch apps.
        .target(name: "CalendarApp", dependencies: ["NotchKit"], path: "Sources/Apps/CalendarApp"),
        .target(name: "NowPlayingApp", dependencies: ["NotchKit"], path: "Sources/Apps/NowPlayingApp"),
        .target(name: "TasksApp", dependencies: ["NotchKit"], path: "Sources/Apps/TasksApp"),
        .target(name: "JobsApp", dependencies: ["NotchKit"], path: "Sources/Apps/JobsApp"),
        .target(name: "ChatApp", dependencies: ["NotchKit", "SwiftTerm"], path: "Sources/Apps/ChatApp"),
        .target(name: "TodayApp", dependencies: ["NotchKit"], path: "Sources/Apps/TodayApp"),
        .target(name: "ShelfApp", dependencies: ["NotchKit"], path: "Sources/Apps/ShelfApp"),
        .target(name: "ClockApp", dependencies: ["NotchKit"], path: "Sources/Apps/ClockApp"),
        // Generated notch apps: scripts that draw with native elements, made by Claude.
        .target(name: "NotchMods", dependencies: ["NotchKit"]),
        // App shell: wires the registry of apps into the engine.
        .executableTarget(
            name: "NotchMan",
            dependencies: ["NotchKit", "NotchEngine", "NotchMods", "CalendarApp", "NowPlayingApp", "TasksApp", "JobsApp", "ChatApp", "TodayApp", "ShelfApp", "ClockApp"]
        ),
        .testTarget(name: "NotchKitTests", dependencies: ["NotchKit"]),
        .testTarget(name: "NotchModsTests", dependencies: ["NotchMods", "NotchKit"]),
        .testTarget(name: "CalendarAppTests", dependencies: ["CalendarApp"]),
        .testTarget(name: "NotchEngineTests", dependencies: ["NotchEngine", "NotchKit", "Voice"]),
        .testTarget(name: "VoiceTests", dependencies: ["Voice", "NotchKit"]),
        .testTarget(name: "TasksAppTests", dependencies: ["TasksApp"]),
        .testTarget(name: "JobsAppTests", dependencies: ["JobsApp"]),
        .testTarget(name: "ChatAppTests", dependencies: ["ChatApp"]),
        .testTarget(name: "NowPlayingAppTests", dependencies: ["NowPlayingApp"]),
        .testTarget(name: "TodayAppTests", dependencies: ["TodayApp", "NotchKit"]),
        .testTarget(name: "ShelfAppTests", dependencies: ["ShelfApp"]),
        .testTarget(name: "ClockAppTests", dependencies: ["ClockApp"]),
    ]
)
