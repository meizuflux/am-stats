// swift-tools-version: 6.2
import Foundation
import PackageDescription

let localCduckdbArtifact = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Vendor/DuckDBLocal/Cduckdb.xcframework")
let useLocalDuckDB = ProcessInfo.processInfo.environment["AMSTATS_DUCKDB_FROM_SOURCE"] != "1"
    && FileManager.default.fileExists(atPath: localCduckdbArtifact.path)

let duckdbProduct: Target.Dependency = useLocalDuckDB
    ? .product(
        name: "DuckDBLocalProduct",
        package: "DuckDBLocal",
        moduleAliases: ["DuckDB": "DuckDBLocalModule"]
    )
    : .product(name: "DuckDB", package: "duckdb-swift")

var dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/duckdb/duckdb-swift.git", exact: "1.1.3"),
    .package(path: "MusicLibraryBridge")
]
if useLocalDuckDB {
    dependencies.append(.package(path: "Vendor/DuckDBLocal"))
}

let package = Package(
    name: "ListeningHistory",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "ListeningHistory", targets: ["ListeningHistory"])
    ],
    dependencies: dependencies,
    targets: [
        .executableTarget(
            name: "ListeningHistory",
            dependencies: [
                duckdbProduct,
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
                duckdbProduct
            ],
            exclude: ["Fixtures"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
