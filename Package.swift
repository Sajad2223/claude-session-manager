// swift-tools-version: 6.0
import PackageDescription

// Small, focused SwiftPM executable. We stay in Swift 5 language mode on purpose:
// the app mutates @Published model state from async job loops that always hop back
// to the main actor, and Swift 6's strict data-race checking would otherwise force a
// lot of ceremony that buys us nothing here. The 6.3 compiler is still used.
let package = Package(
    name: "ClaudeAutoContinue",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ClaudeAutoContinue",
            path: "Sources/ClaudeAutoContinue"
        )
    ],
    swiftLanguageModes: [.v5]
)
