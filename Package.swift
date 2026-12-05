// swift-tools-version: 6.0
import PackageDescription
import Foundation

let xmindCLIInfoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Sources/XmindCLI/Info.plist").path

let package = Package(
    name: "AexusMarginReader",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MarginCore", targets: ["MarginCore"]),
        .library(name: "ReaderEngine", targets: ["ReaderEngine"]),
        .library(name: "MindMapEngine", targets: ["MindMapEngine"]),
        .library(name: "ReviewEngine", targets: ["ReviewEngine"]),
        .library(name: "MarginUI", targets: ["MarginUI"]),
        .executable(name: "aexus-margin", targets: ["MarginCLILauncher"]),
        .executable(name: "aexus-xmind", targets: ["XmindCLI"]),
        .executable(name: "AexusMarginReader", targets: ["MarginApp"])
    ],
    targets: [
        .target(name: "XmindCore", exclude: ["LICENSE-Xmind.txt"]),
        .target(name: "XmindCodec", dependencies: ["XmindCore"]),
        .target(name: "XmindCanvas", dependencies: ["XmindCore", "XmindCodec"]),
        .target(name: "XmindUI", dependencies: ["XmindCore", "XmindCodec", "XmindCanvas"]),
        .target(name: "XmindApp", dependencies: ["XmindCore", "XmindCodec", "XmindCanvas", "XmindUI"]),
        .executableTarget(
            name: "XmindCLI",
            dependencies: ["XmindCore", "XmindCodec", "XmindUI", "XmindCanvas", "MarginCore"],
            exclude: ["Info.plist"],
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                "-Xlinker", xmindCLIInfoPlist
            ])]
        ),
        .testTarget(name: "XmindCoreTests", dependencies: ["XmindCore", "XmindCodec", "XmindCanvas", "XmindUI"]),
        .target(
            name: "MarginCore",
            dependencies: ["XmindCore"],
            path: "Sources/MarginCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "ReaderEngine",
            dependencies: ["MarginCore", "XmindCore"],
            path: "Sources/ReaderEngine",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MindMapEngine",
            dependencies: ["MarginCore", "XmindCore"],
            path: "Sources/MindMapEngine",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "ReviewEngine",
            dependencies: ["MarginCore", "MindMapEngine", "ReaderEngine", "XmindCodec", "XmindCore"],
            path: "Sources/ReviewEngine",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "MarginUI",
            dependencies: ["MarginCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "XmindCore", "XmindCodec", "XmindUI"],
            path: "Sources/MarginUI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MarginCLI",
            dependencies: ["MarginCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "MarginUI", "XmindCore"],
            path: "Sources/MarginCLI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MarginCLILauncher",
            dependencies: ["MarginCLI"],
            path: "Sources/MarginCLILauncher",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MarginApp",
            dependencies: ["MarginCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "MarginUI", "MarginCLI", "XmindApp", "XmindUI"],
            path: "Sources/MarginApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MarginTests",
            dependencies: ["MarginCore", "ReaderEngine", "MindMapEngine", "ReviewEngine", "MarginUI", "XmindCore", "XmindCodec", "XmindCanvas", "XmindUI"],
            path: "Tests/MarginTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
