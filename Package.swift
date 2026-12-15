// swift-tools-version: 5.9
import PackageDescription
import Foundation

// With Command Line Tools only (no Xcode), SwiftPM does not add the Swift Testing
// framework to the search paths, so `swift test` fails with "no such module 'Testing'".
// Point the test target at the copy that ships inside the Command Line Tools.
let cltDeveloper = "/Library/Developer/CommandLineTools/Library/Developer"
let needsCLTTesting = FileManager.default.fileExists(atPath: cltDeveloper + "/Frameworks/Testing.framework")
    && !FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
let testSwiftSettings: [SwiftSetting] = needsCLTTesting ? [.unsafeFlags(["-F", cltDeveloper + "/Frameworks"])] : []
let testLinkerSettings: [LinkerSetting] = needsCLTTesting ? [.unsafeFlags([
    "-F", cltDeveloper + "/Frameworks",
    "-Xlinker", "-rpath", "-Xlinker", cltDeveloper + "/Frameworks",
    "-Xlinker", "-rpath", "-Xlinker", cltDeveloper + "/usr/lib",
])] : []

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
            path: "Tests/PulseCoreTests",
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        ),
    ]
)
