// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AutomicVault5",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "AV5CLI", targets: ["AV5CLI"]),
        .executable(name: "AV5GPG", targets: ["AV5GPG"]),
        .executable(name: "AV5AWS", targets: ["AV5AWS"]),
        .executable(name: "AV5", targets: ["AV5App"]),
        .executable(name: "AV5Helper", targets: ["AV5Helper"]),
        .executable(name: "AV5Installer", targets: ["AV5Installer"]),
    ],
    dependencies: [.package(url: "https://github.com/GraphQLSwift/GraphQL.git", from: "4.2.0")],
    targets: [
        .target(name: "CProcessInfo", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("bsm")]),
        .target(name: "AV5Authorization", dependencies: ["CProcessInfo", .product(name: "GraphQL", package: "GraphQL")]),
        .testTarget(name: "AV5AuthorizationTests", dependencies: ["AV5Authorization", "CProcessInfo"]),
        .executableTarget(name: "StageThreeProbe", dependencies: ["AV5Core", "AV5Authorization"], path: "Tests/StageThreeProbe"),
        .target(name: "AV5Core"),
        .executableTarget(name: "AV5CLI", dependencies: ["AV5Authorization", "CProcessInfo"]),
        .executableTarget(name: "AV5GPG", dependencies: ["AV5Authorization"]),
        .executableTarget(name: "AV5AWS", dependencies: ["AV5Authorization"]),
        .target(name: "AV5UI", dependencies: ["AV5Authorization"]),
        .target(name: "AV5Installation", dependencies: ["CProcessInfo"]),
        .executableTarget(name: "AV5Installer", dependencies: ["AV5Core", "AV5Installation", "CProcessInfo"]),
        .testTarget(name: "AV5InstallationTests", dependencies: ["AV5Installation"]),
        .executableTarget(name: "AV5App", dependencies: ["AV5Core", "AV5Authorization", "AV5UI", "AV5Installation"]),
        .executableTarget(name: "AV5Helper", dependencies: ["AV5Core", "AV5Installation", "AV5Authorization", "CProcessInfo", "AV5UI"]),
        .testTarget(name: "AV5AppTests", dependencies: ["AV5App"]),
        .testTarget(name: "AV5HelperTests", dependencies: ["AV5Helper"]),
        .testTarget(name: "AV5CoreTests", dependencies: ["AV5Core"]),
    ]
)
