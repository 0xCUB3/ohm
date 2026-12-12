// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmAgentRuntime",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "OhmAgentRuntime", targets: ["OhmAgentRuntime"]),
        .executable(name: "ohm", targets: ["OhmCLI"])
    ],
    dependencies: [
        .package(path: "../OhmCore"),
        .package(path: "../OhmMemory"),
        .package(path: "../OhmPageProbe")
    ],
    targets: [
        .target(
            name: "OhmAgentRuntime",
            dependencies: ["OhmCore", "OhmMemory", "OhmPageProbe"]
        ),
        .executableTarget(
            name: "OhmCLI",
            dependencies: ["OhmAgentRuntime", "OhmCore", "OhmMemory", "OhmPageProbe"]
        ),
        .testTarget(
            name: "OhmAgentRuntimeTests",
            dependencies: ["OhmAgentRuntime", "OhmCore", "OhmMemory", "OhmPageProbe"]
        )
    ]
)
