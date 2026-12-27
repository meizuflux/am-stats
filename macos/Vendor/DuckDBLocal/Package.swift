// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DuckDBLocal",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DuckDBLocalProduct", targets: ["DuckDB"])
    ],
    targets: [
        .binaryTarget(
            name: "CduckdbLocal",
            path: "Cduckdb.xcframework"
        ),
        .target(
            name: "DuckDB",
            dependencies: ["CduckdbLocal"],
            path: "Sources/DuckDB",
            linkerSettings: [
                .linkedLibrary("c++")
            ]
        )
    ]
)
