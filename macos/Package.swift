// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ListeningHistory",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ListeningHistory", targets: ["ListeningHistory"])
    ],
    dependencies: [
        .package(url: "https://github.com/duckdb/duckdb-swift.git", exact: "1.1.3"),
        .package(path: "MusicLibraryBridge")
    ],
    targets: [
        .executableTarget(
            name: "ListeningHistory",
            dependencies: [
                .product(name: "DuckDB", package: "duckdb-swift"),
                .product(name: "MusicLibraryBridgeCore", package: "MusicLibraryBridge")
            ],
            resources: [
                .copy("Resources/ChartShaders.metal")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("iTunesLibrary")
            ]
        ),
        .testTarget(
            name: "ListeningHistoryTests",
            dependencies: [
                "ListeningHistory",
                .product(name: "DuckDB", package: "duckdb-swift")
            ],
            exclude: ["Fixtures"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
