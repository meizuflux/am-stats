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
    targets: [
        .executableTarget(
            name: "ListeningHistory",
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
            dependencies: ["ListeningHistory"],
            exclude: ["Fixtures"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
