// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Pip",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Pip", targets: ["Pip"]),
        .library(name: "PipCore", targets: ["PipCore"]),
    ],
    targets: [
        // All logic: feed, state machine, reminder rules, receipts, local backend. No UI.
        .target(name: "PipCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The app: glass pill panel, window, menu-bar item, hotkeys.
        .executableTarget(name: "Pip", dependencies: ["PipCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PipCoreTests", dependencies: ["PipCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PipTests", dependencies: ["Pip", "PipCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
