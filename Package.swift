// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Sweep",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sweep", targets: ["Sweep"]),
    ],
    targets: [
        // The engine: no SwiftUI, so it is testable without a Photos library.
        .target(name: "SweepCore"),
        .executableTarget(name: "Sweep", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"]),
    ]
)
