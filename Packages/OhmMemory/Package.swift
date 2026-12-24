// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmMemory",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "OhmMemory", targets: ["OhmMemory"])
    ],
    dependencies: [
        .package(path: "../OhmCore")
    ],
    targets: [
        .target(
            name: "OhmMemory",
            dependencies: ["OhmCore"],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "OhmMemoryTests",
            dependencies: ["OhmMemory", "OhmCore"],
            resources: [.process("PageInjections.json")]
        )
    ]
)
