// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntentStudio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "IntentStudio", targets: ["IntentStudio"])],
    targets: [
        .target(name: "StudioCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "StudioUI", dependencies: ["StudioCore"]),
        .executableTarget(name: "IntentStudio", dependencies: ["StudioUI"]),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"]),
        .testTarget(name: "StudioUITests", dependencies: ["StudioUI"])
    ]
)
