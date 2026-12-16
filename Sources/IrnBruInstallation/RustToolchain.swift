import Foundation

public struct RustToolchain: Codable, Sendable {
    static let channelPattern = #"^(stable|beta|nightly|[0-9]+\.[0-9]+(\.[0-9]+)?)(-[0-9]{4}-[0-9]{2}-[0-9]{2})?\z"#
    static let proxies = ["rustup", "cargo", "rustc", "rustdoc", "rustfmt", "cargo-fmt", "clippy-driver", "cargo-clippy", "rust-analyzer", "cargo-miri", "rust-lldb", "rust-gdb", "rust-gdbgui", "rls"]
    public let channel: String
    let action: String
    let profile: String?
    let components: [String]
    let targets: [String]
    public var storeName: String { "rustup." + channel }

    static func installedArtifacts(_ manifest: PreparedGeneration) -> Set<String> {
        let prefix = "lib/rustlib/manifest-"
        return Set(manifest.entries.compactMap { entry in
            guard entry.kind == "file", entry.path.hasPrefix(prefix) else { return nil }
            return String(entry.path.dropFirst(prefix.count))
        })
    }

    public init(request: String) throws {
        guard request.utf8.count <= 4096 else { throw BottlePlan.invalid() }
        self = try JSONDecoder().decode(Self.self, from: Data(request.utf8))
        guard BottlePlan.validName(storeName), channel.range(of: Self.channelPattern, options: .regularExpression) != nil,
              ["install", "update", "add", "remove"].contains(action),
              profile == nil || ["minimal", "default", "complete"].contains(profile!),
              components.count + targets.count <= 64,
              (components + targets).allSatisfy({ BottlePlan.validName($0) && $0.first?.isLetter == true }) else {
            throw InstallError.message("Unsupported Rust toolchain request.")
        }
    }
}

public enum PreparedPackage: Sendable {
    case npm(NpmPackage)
    case go(GoTool)
    case uv(UVPython)
    case cargo(CargoTool)
    case rust(RustToolchain)

    public init?(wire: String) throws {
        if wire.hasPrefix("npm:") { self = .npm(try NpmPackage(String(wire.dropFirst(4)))) }
        else if wire.hasPrefix("uv:") { self = .uv(try UVPython(String(wire.dropFirst(3)))) }
        else if wire.hasPrefix("go:") { self = .go(try GoTool(String(wire.dropFirst(3)))) }
        else if wire.hasPrefix("cargo:") { self = .cargo(try CargoTool(request: String(wire.dropFirst(6)))) }
        else if wire.hasPrefix("rustup:") { self = .rust(try RustToolchain(request: String(wire.dropFirst(7)))) }
        else { return nil }
    }

    public var storeName: String {
        switch self { case .uv(let p): p.storeName; case .npm(let p): p.storeName; case .go(let p): p.storeName; case .cargo(let p): p.storeName; case .rust(let p): p.storeName }
    }
    public var displayName: String {
        if case .go(let tool) = self { return tool.path }
        if case .cargo(let tool) = self { return tool.name }
        return storeName
    }
    var requestFile: String {
        switch self { case .uv: "uv-request.json"; case .npm: "npm-request.json"; case .go: "go-request.json"; case .cargo: "cargo-request.json"; case .rust: "rustup-request.json" }
    }
    func requestData() throws -> Data {
        switch self {
        case .npm(let p): try JSONEncoder().encode(["name": p.name, "spec": p.spec])
        case .uv(let p): try JSONEncoder().encode(p.version)
        case .go(let p): try JSONEncoder().encode(["spec": p.spec])
        case .cargo(let p): try JSONEncoder().encode(p)
        case .rust(let p): try JSONEncoder().encode(p)
        }
    }
    public func validate(_ plan: BottlePlan) throws {
        switch self {
        case .npm(let p): try plan.validateNpmRequest(p)
        case .cargo(let p): try p.validate(plan)
        case .go(let tool):
            guard plan.generations.count == 1, let item = plan.generations.first,
                  item.identity.name == tool.storeName, item.identity.goPackagePath == tool.path else { throw BottlePlan.invalid() }
        case .uv:
            guard plan.generations.count == 1, let item = plan.generations.first,
                  item.identity.recipe == "uv-python-v1", item.identity.name == storeName else { throw BottlePlan.invalid() }
        case .rust:
            guard plan.generations.count == 1, let item = plan.generations.first,
                  item.identity.recipe == "rust-toolchain-v1", item.identity.name == storeName else { throw BottlePlan.invalid() }
        }
    }
}

extension BottleReview {
    public var rustChannel: String? {
        requested.hasPrefix("rustup.") && !requested.contains(",") ? String(requested.dropFirst(7)) : nil
    }
}
