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
    .target(name: "Settings", dependencies: ["Gestures", "Intent"]),
    .target(name: "Onboarding", dependencies: ["Gestures", "Perception"]),
    .target(name: "Simulation", dependencies: ["Gestures", "Intent", "Onboarding", "Perception"]),
    .target(name: "Spatial", dependencies: ["Gestures", "Perception"]),
    .target(name: "SpatialSimulation", dependencies: ["Gestures", "Perception", "Simulation", "Spatial"]),
<<<<<<< HEAD
    .target(name: "Hologram", dependencies: ["Diagnostics", "Gestures", "Intent", "Perception", "Spatial"]),
    .target(name: "Plugins", dependencies: ["Gestures", "Intent"]),
    .target(name: "StarkSimulation", dependencies: ["Gestures", "Intent", "Perception", "Simulation", "Spatial"]),
    .target(name: "HologramSimulation", dependencies: ["Gestures", "Hologram", "Intent", "Perception", "Plugins", "Simulation", "Spatial"]),
    .executableTarget(name: "ReplayTool", dependencies: ["Intent", "Perception"]),
    .executableTarget(name: "BenchTool", dependencies: ["Simulation", "SpatialSimulation", "StarkSimulation", "HologramSimulation"]),
=======
    .executableTarget(name: "ReplayTool", dependencies: ["Intent", "Perception"]),
    .executableTarget(name: "BenchTool", dependencies: ["Simulation", "SpatialSimulation"]),
>>>>>>> origin/capy/phase-4-any-screen
    .testTarget(name: "DiagnosticsTests", dependencies: ["Diagnostics"]),
    .testTarget(name: "PerceptionTests", dependencies: ["Perception", "Gestures"]),
    .testTarget(name: "GesturesTests", dependencies: ["Gestures", "Perception"]),
    .testTarget(name: "IntentTests", dependencies: ["Intent", "Gestures", "Perception"]),
    .testTarget(name: "OnboardingTests", dependencies: ["Onboarding", "Gestures", "Perception"]),
    .testTarget(name: "SimulationTests", dependencies: ["Simulation", "Onboarding", "Intent", "Gestures", "Perception"]),
    .testTarget(name: "SpatialTests", dependencies: ["Spatial", "Gestures", "Perception"]),
    .testTarget(name: "SpatialSimulationTests", dependencies: ["SpatialSimulation", "Spatial", "Simulation", "Perception"]),
<<<<<<< HEAD
    .testTarget(name: "StarkTests", dependencies: ["StarkSimulation", "Hologram", "Simulation", "Intent", "Gestures", "Perception"]),
    .testTarget(name: "HologramTests", dependencies: ["Hologram", "HologramSimulation", "Intent", "Spatial", "Perception"]),
    .testTarget(name: "PluginsTests", dependencies: ["Plugins", "HologramSimulation", "Intent", "Gestures"]),
=======
>>>>>>> origin/capy/phase-4-any-screen
    .testTarget(name: "SettingsTests", dependencies: ["Settings", "Gestures", "Intent", "Perception"])
]
var products: [Product] = [
    .executable(name: "tonystark-replay", targets: ["ReplayTool"]),
    .executable(name: "tonystark-bench", targets: ["BenchTool"])
]

#if os(macOS)
targets += [
    .target(name: "Actions", dependencies: ["Gestures", "Intent", "Perception"]),
    .target(name: "HUD", dependencies: ["Diagnostics", "Intent", "Perception"]),
    .target(name: "HologramUI", dependencies: ["Diagnostics", "Hologram", "Intent", "Perception", "Spatial"]),
    .testTarget(name: "HologramUITests", dependencies: ["HologramUI", "Hologram", "Intent"]),
    .executableTarget(name: "TonyStark", dependencies: [
<<<<<<< HEAD
        "Actions", "Diagnostics", "Gestures", "HUD", "HologramUI", "Hologram", "Intent", "Onboarding", "Perception", "Plugins", "Settings", "Spatial"
=======
        "Actions", "Diagnostics", "Gestures", "HUD", "Intent", "Onboarding", "Perception", "Settings", "Spatial"
>>>>>>> origin/capy/phase-4-any-screen
    ])
]
products.append(.executable(name: "TonyStark", targets: ["TonyStark"]))
#endif

let package = Package(
    name: "TonyStark",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
