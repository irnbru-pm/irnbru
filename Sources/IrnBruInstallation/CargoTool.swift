import Foundation

public struct CargoTool: Codable, Sendable {
    let channel: String
    let name: String
    let version: String?
    let binstall: Bool
    let fallback: Bool?
    let locked: Bool
    let signed: Bool
    var storeName: String { "cargo." + name }

    init(request: String) throws {
        guard request.utf8.count <= 1024 else { throw BottlePlan.invalid() }
        self = try JSONDecoder().decode(Self.self, from: Data(request.utf8))
        guard Self.validName(name), version.map(Self.validVersion) != false,
              channel.utf8.count <= 80, channel.range(of: RustToolchain.channelPattern, options: .regularExpression) != nil,
              fallback != true || (binstall && !signed),
              !(binstall && locked), !(!binstall && signed) else { throw BottlePlan.invalid() }
    }

    static func validName(_ name: String) -> Bool {
        name != "cargo-binstall" && name.utf8.count <= 64 &&
            name.range(of: #"^[a-z][a-z0-9_-]*\z"#, options: .regularExpression) != nil
    }

    private static func validVersion(_ version: String) -> Bool {
        version.utf8.count <= 128 && PreparedGeneration.component(version) &&
            version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.+-]*)?\z"#, options: .regularExpression) != nil
    }

    static func validate(_ manifest: PreparedGeneration, identity: PreparedGeneration.Identity) throws {
        let crate = String(identity.name.dropFirst("cargo.".count))
        guard validName(crate), validVersion(identity.version), identity.dependencies.isEmpty,
              identity.keg_only == false, ["cargo", "binstall"].contains(identity.bottle_tag),
              identity.bottle_url == "https://crates.io/crates/" + crate,
              identity.preparation_digest == identity.bottle_digest,
              manifest.entries.count > 1, manifest.entries.count <= 129,
              manifest.entries.contains(where: { $0.path == "bin" && $0.kind == "directory" }),
              manifest.entries.allSatisfy({ entry in
                  if entry.path == "bin" { return entry.kind == "directory" }
                  return entry.path.hasPrefix("bin/") && PreparedGeneration.component(String(entry.path.dropFirst(4))) &&
                      entry.kind == "file" && entry.executable == true && entry.owner_writable != true
              }) else { throw BottlePlan.invalid() }
    }

    func validate(_ plan: BottlePlan) throws {
        guard plan.generations.count == 1, let item = plan.generations.first,
              item.identity.recipe == "cargo-tool-v1", item.identity.name == storeName,
              item.identity.bottle_tag == (binstall ? "binstall" : "cargo") ||
                (fallback == true && item.identity.bottle_tag == "cargo"),
              version.map({ $0 == item.identity.version }) != false else { throw BottlePlan.invalid() }
    }
}

extension BottleReview {
    public var cargoCrateName: String? {
        guard packages.count == 1, let key = packages.first?.name, key.hasPrefix("cargo.") else { return nil }
        return String(key.dropFirst("cargo.".count))
    }
}
