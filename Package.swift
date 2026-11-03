// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AutomicVault5",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "AV5", targets: ["AV5App"]),
        .executable(name: "AV5Helper", targets: ["AV5Helper"]),
        .executable(name: "AV5Installer", targets: ["AV5Installer"]),
    ],
    targets: [
        .target(name: "AV5Core"),
        .target(name: "AV5Installation"),
        .executableTarget(name: "AV5Installer", dependencies: ["AV5Core", "AV5Installation"]),
        .testTarget(name: "AV5InstallationTests", dependencies: ["AV5Installation"]),
        .executableTarget(name: "AV5App", dependencies: ["AV5Core"]),
        .executableTarget(name: "AV5Helper", dependencies: ["AV5Core", "AV5Installation"]),
        .testTarget(name: "AV5CoreTests", dependencies: ["AV5Core"]),
    ]
)
