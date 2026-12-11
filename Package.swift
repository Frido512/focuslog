// swift-tools-version:5.9
import PackageDescription

// One executable target; no dependencies. Builds with Xcode Command Line Tools only.
let package = Package(
    name: "FocusLog",
    platforms: [.macOS(.v13)],
    targets: [.executableTarget(name: "FocusLog", path: "Sources")]
)
