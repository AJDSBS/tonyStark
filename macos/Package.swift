// swift-tools-version: 6.0
import PackageDescription

// Perception, Gestures, Intent and Diagnostics depend only on Foundation, so they
// build and test on any host. The AppKit modules and the app exist on macOS only.
var targets: [Target] = [
    .target(name: "Diagnostics"),
    .target(name: "CMediaPipe"),
    .target(name: "Perception", dependencies: ["Diagnostics", "CMediaPipe"]),
    .target(name: "Gestures", dependencies: ["Perception"]),
    .target(name: "Intent", dependencies: ["Diagnostics", "Gestures", "Perception"]),
    .target(name: "Settings", dependencies: ["Gestures", "Intent", "Spatial"]),
    .target(name: "Onboarding", dependencies: ["Gestures", "Perception"]),
    .target(name: "Simulation", dependencies: ["Gestures", "Intent", "Onboarding", "Perception"]),
    .target(name: "Spatial", dependencies: ["Gestures", "Perception"]),
    .target(name: "SpatialSimulation", dependencies: ["Gestures", "Perception", "Simulation", "Spatial"]),
    .target(name: "Hologram", dependencies: ["Diagnostics", "Gestures", "Intent", "Perception", "Spatial"]),
    .target(name: "Plugins", dependencies: ["Gestures", "Intent"]),
    .target(name: "StarkSimulation", dependencies: ["Gestures", "Intent", "Perception", "Simulation", "Spatial"]),
    .target(name: "HologramSimulation", dependencies: ["Gestures", "Hologram", "Intent", "Perception", "Plugins", "Simulation", "Spatial"]),
    .target(name: "AppCore", dependencies: ["Diagnostics", "Gestures", "Intent", "Onboarding", "Perception", "Plugins", "Settings", "Spatial", "Voice"]),
    .target(name: "Updates"),
    .target(name: "Voice", dependencies: ["Diagnostics", "Intent", "Perception"], exclude: ["README.md", "LICENSING.md"]),
    .target(name: "VoiceSimulation", dependencies: ["Intent", "Perception", "Simulation", "Voice"]),
    .executableTarget(name: "ReplayTool", dependencies: ["Intent", "Perception"]),
    .executableTarget(name: "BenchTool", dependencies: ["Simulation", "SpatialSimulation", "StarkSimulation", "HologramSimulation", "VoiceSimulation"]),
    .testTarget(name: "DiagnosticsTests", dependencies: ["Diagnostics"]),
    .testTarget(name: "PerceptionTests", dependencies: ["Perception", "Gestures"]),
    .testTarget(name: "GesturesTests", dependencies: ["Gestures", "Perception"]),
    .testTarget(name: "IntentTests", dependencies: ["Intent", "Gestures", "Perception"]),
    .testTarget(name: "OnboardingTests", dependencies: ["Onboarding", "Gestures", "Perception"]),
    .testTarget(name: "SimulationTests", dependencies: ["Simulation", "Onboarding", "Intent", "Gestures", "Perception"]),
    .testTarget(name: "SpatialTests", dependencies: ["Spatial", "Gestures", "Perception"]),
    .testTarget(name: "SpatialSimulationTests", dependencies: ["SpatialSimulation", "Spatial", "Simulation", "Perception"]),
    .testTarget(name: "StarkTests", dependencies: ["StarkSimulation", "Hologram", "Simulation", "Intent", "Gestures", "Perception"]),
    .testTarget(name: "HologramTests", dependencies: ["Hologram", "HologramSimulation", "Intent", "Spatial", "Perception"]),
    .testTarget(name: "PluginsTests", dependencies: ["Plugins", "HologramSimulation", "Intent", "Gestures"]),
    .testTarget(name: "SettingsTests", dependencies: ["Settings", "Gestures", "Intent", "Perception", "Spatial"]),
    .testTarget(name: "UpdatesTests", dependencies: ["Updates"]),
    .testTarget(name: "AppCoreTests", dependencies: ["AppCore", "Hologram", "Simulation", "SpatialSimulation", "VoiceSimulation", "Voice", "Plugins", "Settings", "Spatial", "Onboarding", "Intent", "Gestures", "Perception"]),
    .testTarget(name: "VoiceTests", dependencies: ["Voice", "VoiceSimulation", "Intent", "Perception"])
]
var products: [Product] = [
    .executable(name: "tonystark-replay", targets: ["ReplayTool"]),
    .executable(name: "tonystark-bench", targets: ["BenchTool"])
]

var dependencies: [Package.Dependency] = []

#if os(macOS)
dependencies.append(.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"))
dependencies.append(.package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.1.1"))
targets += [
    .target(name: "Actions", dependencies: ["Gestures", "Intent", "Perception"]),
    .target(name: "HUD", dependencies: ["Diagnostics", "Intent", "Perception"]),
    .target(name: "HologramUI", dependencies: ["Diagnostics", "Hologram", "Intent", "Perception", "Spatial"]),
    .testTarget(name: "HologramUITests", dependencies: ["HologramUI", "Hologram", "Intent"]),
    .target(name: "VoiceMac", dependencies: [
        "Actions", "Diagnostics", "Intent", "Perception", "Voice", .product(name: "WhisperKit", package: "WhisperKit")
    ]),
    .executableTarget(name: "TonyStark", dependencies: [
        "Actions", "AppCore", "Diagnostics", "Gestures", "HUD", "HologramUI", "Hologram", "Intent", "Onboarding", "Perception", "Plugins", "Settings", "Spatial", "Updates", "Voice", "VoiceMac",
        .product(name: "Sparkle", package: "Sparkle")
    ])
]
products.append(.executable(name: "TonyStark", targets: ["TonyStark"]))
#endif

let package = Package(
    name: "TonyStark",
    platforms: [.macOS(.v14)],
    products: products,
    dependencies: dependencies,
    targets: targets,
    swiftLanguageModes: [.v5]
)
