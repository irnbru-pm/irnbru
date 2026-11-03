// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AutomicVault5",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "AV5", targets: ["AV5App"]),
        .executable(name: "AV5Helper", targets: ["AV5Helper"]),
    ],
    targets: [
        .target(name: "AV5Core"),
        .executableTarget(name: "AV5App", dependencies: ["AV5Core"]),
        .executableTarget(name: "AV5Helper", dependencies: ["AV5Core"]),
        .testTarget(name: "AV5CoreTests", dependencies: ["AV5Core"]),
    ]
)
