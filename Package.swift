// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PodiatryPulse",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PodiatryPulse", targets: ["PodiatryPulse"]),
        .executable(name: "pulse-cli", targets: ["PulseCLI"]),
        .library(name: "PulseCore", targets: ["PulseCore"]),
    ],
    targets: [
        .target(
            name: "PulseCore",
            path: "Sources/PulseCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "PodiatryPulse",
            dependencies: ["PulseCore"],
            path: "Sources/PodiatryPulse"
        ),
        .executableTarget(
            name: "PulseCLI",
            dependencies: ["PulseCore"],
            path: "Sources/PulseCLI"
        ),
        .testTarget(
            name: "PulseCoreTests",
            dependencies: ["PulseCore"],
            path: "Tests/PulseCoreTests"
        ),
    ]
)
