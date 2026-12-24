// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OhmDeviceLink",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "OhmDeviceLink", targets: ["OhmDeviceLink"]),
        .library(name: "OhmDeviceLinkHost", targets: ["OhmDeviceLinkHost"]),
        .executable(name: "ohmd", targets: ["OhmDaemon"]),
    ],
    dependencies: [
        .package(path: "../OhmCore"),
        .package(path: "../OhmAgentRuntime"),
    ],
    targets: [
        .target(
            name: "OhmDeviceLink",
            dependencies: [
                .product(name: "OhmCore", package: "OhmCore")
            ]
        ),
        .target(
            name: "OhmDeviceLinkHost",
            dependencies: [
                "OhmDeviceLink",
                .product(name: "OhmCore", package: "OhmCore"),
                .product(name: "OhmAgentRuntime", package: "OhmAgentRuntime"),
            ]
        ),
        .executableTarget(
            name: "OhmDaemon",
            dependencies: [
                "OhmDeviceLink",
                "OhmDeviceLinkHost",
                .product(name: "OhmCore", package: "OhmCore"),
                .product(name: "OhmAgentRuntime", package: "OhmAgentRuntime"),
            ]
        ),
        .testTarget(
            name: "OhmDeviceLinkTests",
            dependencies: [
                "OhmDeviceLink",
                "OhmDeviceLinkHost",
                .product(name: "OhmCore", package: "OhmCore"),
                .product(name: "OhmAgentRuntime", package: "OhmAgentRuntime"),
            ]
        ),
    ]
)
