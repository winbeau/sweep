// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sweep",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SweepCore", targets: ["SweepCore"]),
        .executable(name: "sweep", targets: ["sweep"]),
        .executable(name: "SweepApp", targets: ["SweepApp"])
    ],
    targets: [
        .target(name: "SweepCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "sweep", dependencies: ["SweepCore"], path: "Sources/SweepCLI"),
        .executableTarget(name: "SweepApp", dependencies: ["SweepCore"], resources: [.process("Resources")]),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepAppTests", dependencies: ["SweepApp", "SweepCore"])
    ]
)
