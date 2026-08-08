// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ISOToPBP",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "ISOToPBPCore",
            path: "Sources/ISOToPBPCore",
            // The catalog is the source of truth, but SwiftPM copies it
            // verbatim instead of compiling it. scripts/build-localizations.sh
            // turns it into the .lproj bundles under Resources/.
            exclude: ["Localizable.xcstrings"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "ISOToPBP",
            dependencies: ["ISOToPBPCore"],
            path: "Sources/ISOToPBP",
            exclude: ["Localizable.xcstrings"],
            resources: [.process("Resources")]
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
