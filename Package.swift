// swift-tools-version: 6.2
import PackageDescription
import Foundation

// Older app builds left local signing pins in the installation target.
let retiredPins = ["Az", "Doctl", "Firebase", "Fly", "Gcloud", "Railway", "Supabase", "Vercel"]
    .map { "Generated" + $0 + "Pin.swift" }
    .filter { FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Sources/IrnBruInstallation/" + $0).path) }

let package = Package(
    name: "IrnBru",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "IrnBruPackageBridge", type: .static, targets: ["IrnBruPackageBridge"]),
        .library(name: "IrnBruScriptRunner", type: .static, targets: ["IrnBruScriptRunner"]),
        .executable(name: "IrnBruGPG", targets: ["IrnBruGPG"]),
        .executable(name: "IrnBruAWS", targets: ["IrnBruAWS"]),
        .executable(name: "IrnBru", targets: ["IrnBruApp"]),
        .executable(name: "IrnBruHelper", targets: ["IrnBruHelper"]),
        .executable(name: "IrnBruInstaller", targets: ["IrnBruInstaller"]),
    ],
    dependencies: [
        .package(url: "https://github.com/GraphQLSwift/GraphQL.git", from: "4.2.0"),
        .package(url: "https://github.com/mxcl/AppUpdater.git", from: "4.2.2"),
    ],
    targets: [
        .target(name: "CProcessInfo", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("bsm")]),
        .target(name: "IrnBruAuthorization", dependencies: ["CProcessInfo", .product(name: "GraphQL", package: "GraphQL")]),
        .testTarget(name: "IrnBruAuthorizationTests", dependencies: ["IrnBruAuthorization", "CProcessInfo"]),
        .executableTarget(name: "ManagementProbe", dependencies: ["IrnBruCore", "IrnBruAuthorization"], path: "Tests/Integration/ManagementProbe"),
        .target(name: "IrnBruCore"),
        .target(name: "IrnBruPackageBridge", dependencies: ["IrnBruCore"]),
        .target(name: "IrnBruScriptRunner", dependencies: ["IrnBruAuthorization", "CProcessInfo"]),
        .executableTarget(name: "IrnBruGPG", dependencies: ["IrnBruAuthorization", "CProcessInfo"]),
        .executableTarget(name: "IrnBruAWS", dependencies: ["IrnBruAuthorization", "CProcessInfo"]),
        .target(name: "IrnBruUI", dependencies: ["IrnBruAuthorization"]),
        .target(name: "IrnBruInstallation", dependencies: ["CProcessInfo", "IrnBruCore"], exclude: retiredPins),
        .executableTarget(name: "IrnBruInstaller", dependencies: ["IrnBruCore", "IrnBruInstallation", "CProcessInfo"]),
        .testTarget(name: "IrnBruInstallationTests", dependencies: ["IrnBruInstallation"]),
        .executableTarget(name: "IrnBruApp", dependencies: ["AppUpdater", "IrnBruCore", "IrnBruAuthorization", "IrnBruUI", "IrnBruInstallation"], resources: [.copy("Resources/SidebarMarks"), .copy("Resources/AWSPreview.jpg"), .copy("Resources/AzurePreview.jpg"), .copy("Resources/FlyPreview.jpg"), .copy("Resources/CloudflarePreview.jpg"), .copy("Resources/VercelPreview.jpg"), .copy("Resources/FirebasePreview.jpg"), .copy("Resources/RailwayPreview.jpg"), .copy("Resources/SupabasePreview.jpg"), .copy("Resources/DigitalOceanPreview.jpg"), .copy("Resources/Tour"), .copy("Resources/PackageCatalog.json")]),
        .executableTarget(name: "IrnBruHelper", dependencies: ["AppUpdater", "IrnBruCore", "IrnBruInstallation", "IrnBruAuthorization", "CProcessInfo", "IrnBruUI"]),
        .target(name: "AppKitTestSupport", path: "Tests/AppKitTestSupport"),
        .testTarget(name: "IrnBruAppTests", dependencies: ["IrnBruApp", "AppKitTestSupport"]),
        .testTarget(name: "IrnBruHelperTests", dependencies: ["IrnBruHelper", "AppKitTestSupport"]),
        .testTarget(name: "IrnBruCoreTests", dependencies: ["IrnBruCore"]),
    ]
)
