// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "N1RemoteApp",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "N1Core", targets: ["N1Core"]),
        .executable(name: "N1RemoteApp", targets: ["N1RemoteApp"]),
    ],
    targets: [
        .target(
            name: "N1Core",
            path: "Sources/N1Core",
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .executableTarget(
            name: "N1RemoteApp",
            dependencies: ["N1Core"],
            path: "Sources/N1RemoteApp"
        ),
        .testTarget(
            name: "N1CoreTests",
            dependencies: ["N1Core"],
            path: "Tests/N1CoreTests"
        ),
    ]
)
