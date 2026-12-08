// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "display-guard",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "display-guard", targets: ["display-guard"]),
        .executable(name: "DisplayGuardApp", targets: ["DisplayGuardApp"]),
        .library(name: "DisplayGuardCore", targets: ["DisplayGuardCore"]),
    ],
    targets: [
        .target(
            name: "DisplayGuardCore",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit"),
            ]
        ),
        .executableTarget(name: "display-guard", dependencies: ["DisplayGuardCore"]),
        .executableTarget(name: "DisplayGuardApp", dependencies: ["DisplayGuardCore"]),
        .testTarget(name: "DisplayGuardTests", dependencies: ["DisplayGuardCore", "DisplayGuardApp"]),
    ]
)
