// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThrustBenchKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "ThrustBenchCore",
            targets: ["ThrustBenchCore"]
        ),
        .library(
            name: "ThrustBenchUI",
            targets: ["ThrustBenchUI"]
        ),
    ],
    targets: [
        .target(
            name: "ThrustBenchCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "ThrustBenchUI",
            dependencies: ["ThrustBenchCore"]
        ),
        .testTarget(
            name: "ThrustBenchCoreTests",
            dependencies: ["ThrustBenchCore", "ThrustBenchUI"]
        ),
    ]
)
