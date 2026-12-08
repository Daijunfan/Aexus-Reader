// swift-tools-version: 6.0
import PackageDescription
import Foundation

let mindMapCLIInfoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Sources/MindMapCLI/Info.plist").path

let package = Package(
    name: "AexusReader",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AexusCore", targets: ["AexusCore"]),
        .library(name: "ReaderEngine", targets: ["ReaderEngine"]),
        .library(name: "MindMapEngine", targets: ["MindMapEngine"]),
        .library(name: "ReviewEngine", targets: ["ReviewEngine"]),
        .library(name: "AexusUI", targets: ["AexusUI"]),
        .executable(name: "aexus-reader", targets: ["AexusCLILauncher"]),
        .executable(name: "aexus-mind", targets: ["MindMapCLI"]),
        .executable(name: "AexusReader", targets: ["AexusApp"])
    ],
    targets: [
        .target(name: "MindMapCore", exclude: ["LICENSE-MindMap.txt"]),
        .target(name: "MindMapCodec", dependencies: ["MindMapCore"]),
        .target(name: "MindMapCanvas", dependencies: ["MindMapCore", "MindMapCodec"]),
        .target(name: "MindMapUI", dependencies: ["MindMapCore", "MindMapCodec", "MindMapCanvas"]),
        .target(name: "MindMapApp", dependencies: ["MindMapCore", "MindMapCodec", "MindMapCanvas", "MindMapUI"]),
        .executableTarget(
            name: "MindMapCLI",
            dependencies: ["MindMapCore", "MindMapCodec", "MindMapUI", "MindMapCanvas", "AexusCore"],
            exclude: ["Info.plist"],
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                "-Xlinker", mindMapCLIInfoPlist
            ])]
        ),
        .testTarget(name: "MindMapCoreTests", dependencies: ["MindMapCore", "MindMapCodec", "MindMapCanvas", "MindMapUI"]),
        .target(
            name: "AexusCore",
            dependencies: ["MindMapCore"],
            path: "Sources/AexusCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "ReaderEngine",
            dependencies: ["AexusCore", "MindMapCore"],
            path: "Sources/ReaderEngine",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MindMapEngine",
            dependencies: ["AexusCore", "MindMapCore"],
            path: "Sources/MindMapEngine",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "ReviewEngine",
            dependencies: ["AexusCore", "MindMapEngine", "ReaderEngine", "MindMapCodec", "MindMapCore"],
            path: "Sources/ReviewEngine",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "AexusUI",
            dependencies: ["AexusCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "MindMapCore", "MindMapCodec", "MindMapUI"],
            path: "Sources/AexusUI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "AexusCLI",
            dependencies: ["AexusCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "AexusUI", "MindMapCore"],
            path: "Sources/AexusCLI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "AexusCLILauncher",
            dependencies: ["AexusCLI"],
            path: "Sources/AexusCLILauncher",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "AexusApp",
            dependencies: ["AexusCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "AexusUI", "AexusCLI", "MindMapApp", "MindMapUI"],
            path: "Sources/AexusApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "AexusTests",
            dependencies: ["AexusCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "AexusUI", "MindMapCore", "MindMapCodec", "MindMapCanvas", "MindMapUI"],
            path: "Tests/AexusTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
