// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmPageProbe",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "OhmPageProbe", targets: ["OhmPageProbe"])
    ],
    dependencies: [
        .package(path: "../OhmCore")
    ],
    targets: [
        .target(
            name: "OhmPageProbe",
            dependencies: ["OhmCore"]
        ),
        .testTarget(
            name: "OhmPageProbeTests",
            dependencies: ["OhmPageProbe", "OhmCore"]
        )
    ]
)
