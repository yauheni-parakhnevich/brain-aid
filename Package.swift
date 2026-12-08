// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "teleprompter",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "TeleprompterCore"),
        .executableTarget(name: "Teleprompter", dependencies: ["TeleprompterCore"],
                          exclude: ["Info.plist"]),
        // Dependency-free runner (Command Line Tools has no XCTest/swift-testing).
        // Run with: swift run TeleprompterTests
        .executableTarget(name: "TeleprompterTests", dependencies: ["TeleprompterCore"]),
    ]
)
