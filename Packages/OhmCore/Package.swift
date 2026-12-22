// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "OhmCore", targets: ["OhmCore"])
    ],
    targets: [
        .target(
            name: "OhmCore",
            resources: [.copy("AskPack")]
        ),
        .testTarget(
            name: "OhmCoreTests",
            dependencies: ["OhmCore"]
        ),
    ]
)
