// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PlatformKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PlatformKit", targets: ["PlatformKit"]),
        .library(name: "PlatformAppCore", targets: ["PlatformAppCore"]),
    ],
    targets: [
        // The wire: sign-in, tRPC, live events, ACP and the projections.
        .target(name: "PlatformKit"),
        // The app's state, with no UI, so it builds and tests off-device.
        .target(name: "PlatformAppCore", dependencies: ["PlatformKit"]),
        .testTarget(name: "PlatformKitTests", dependencies: ["PlatformKit"]),
        .testTarget(
            name: "PlatformAppCoreTests", dependencies: ["PlatformAppCore", "PlatformKit"]),
    ]
)
