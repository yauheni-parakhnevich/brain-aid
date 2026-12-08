// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "brain-aid",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "BrainAidCore"),
        .executableTarget(name: "BrainAid", dependencies: ["BrainAidCore"],
                          exclude: ["Info.plist"]),
        // Dependency-free runner (Command Line Tools has no XCTest/swift-testing).
        // Run with: swift run BrainAidTests
        .executableTarget(name: "BrainAidTests", dependencies: ["BrainAidCore"]),
    ]
)
