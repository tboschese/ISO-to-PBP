// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ISOToPBP",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ISOToPBPCore",
            path: "Sources/ISOToPBPCore"
        ),
        .executableTarget(
            name: "ISOToPBP",
            dependencies: ["ISOToPBPCore"],
            path: "Sources/ISOToPBP"
        ),
        .testTarget(
            name: "EngineTests",
            dependencies: ["ISOToPBPCore"],
            path: "Tests/EngineTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "InputTests",
            dependencies: ["ISOToPBPCore"],
            path: "Tests/InputTests"
        ),
        .testTarget(
            name: "QueueTests",
            dependencies: ["ISOToPBPCore"],
            path: "Tests/QueueTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
