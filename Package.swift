// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MarkdownEditor",
    defaultLocalization: "en",
    platforms: [.macOS(.v27)],
    products: [
        .executable(name: "MarkdownEditor", targets: ["MarkdownEditor"]),
        .library(name: "MarkdownCore", targets: ["MarkdownCore"]),
    ],
    targets: [
        .target(name: "MarkdownCore", path: "Sources/MarkdownCore"),
        .executableTarget(
            name: "MarkdownEditor",
            dependencies: ["MarkdownCore"],
            path: "Sources/MarkdownEditor",
            resources: [.process("Resources")],
            // UI code runs on the main actor unless marked otherwise
            // (e.g. `@concurrent` background parsing).
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "MarkdownCoreTests",
            dependencies: ["MarkdownCore"],
            path: "Tests/MarkdownCoreTests",
            resources: [.copy("Resources")]
        ),
    ]
)
