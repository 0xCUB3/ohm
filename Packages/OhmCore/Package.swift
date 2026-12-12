// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "OhmCore", targets: ["OhmCore"])
    ],
    targets: [
        .target(
            name: "OhmCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "OhmCoreTests",
            dependencies: ["OhmCore"]
        )
    ]
)
