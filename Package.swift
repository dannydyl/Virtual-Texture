// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VirtualTexture",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/Kyome22/OpenMultitouchSupport", from: "3.0.3"),
    ],
    targets: [
        .target(
            name: "HapticBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
            ]
        ),
        .executableTarget(
            name: "VirtualTexture",
            dependencies: [
                "HapticBridge",
                .product(name: "OpenMultitouchSupport", package: "OpenMultitouchSupport"),
            ]
        ),
    ]
)
