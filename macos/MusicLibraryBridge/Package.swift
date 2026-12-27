// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MusicLibraryBridge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MusicLibraryBridgeCore", targets: ["MusicLibraryBridgeCore"]),
        .executable(name: "music-library-bridge", targets: ["MusicLibraryBridge"])
    ],
    targets: [
        .target(
            name: "MusicLibraryBridgeCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "MusicLibraryBridge",
            dependencies: ["MusicLibraryBridgeCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("iTunesLibrary")
            ]
        ),
        .testTarget(
            name: "MusicLibraryBridgeCoreTests",
            dependencies: ["MusicLibraryBridgeCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
