// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntentStudio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "IntentStudio", targets: ["IntentStudio"])],
    targets: [
        .target(name: "MarkdownEngine", path: "Vendor/MarkdownEngine/Sources/MarkdownEngine"),
        .target(name: "StudioCore"),
        .systemLibrary(name: "CZlib"),
        .target(name: "StudioUI", dependencies: ["StudioCore", "MarkdownEngine", "CZlib"]),
        .executableTarget(name: "IntentStudio", dependencies: ["StudioUI"]),
        .testTarget(name: "MarkdownEngineTests", dependencies: ["MarkdownEngine"], path: "Vendor/MarkdownEngine/Tests/MarkdownEngineTests"),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore", "MarkdownEngine"]),
        .testTarget(name: "StudioUITests", dependencies: ["StudioUI", "MarkdownEngine"])
    ]
)
