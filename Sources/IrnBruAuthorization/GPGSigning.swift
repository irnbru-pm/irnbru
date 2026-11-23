import Foundation

public struct GPGCredential: Codable, Sendable {
    public var privateKey: String
    public var publicKey: String = ""
    public var fingerprint: String?
    public var passphrase: String
    public init(privateKey: String = "", passphrase: String = "") { self.privateKey = privateKey; self.passphrase = passphrase }
}
public struct GPGConfiguration: Codable, Sendable {
    public var generation = UUID()
    public private(set) var keyNames: [Int: String] = [:]
    public var hasKeyPolicies = false
    public var keyCount = 0
    public var launcherSlots: [String: Int] = [:]
    public var publicKeys: [String: String] = [:]
    public init() {}

    private enum CodingKeys: CodingKey { case generation, hasKeyPolicies, keyNames, keyCount, launcherSlots, publicKeys }
    private enum LegacyKeys: CodingKey { case alternateLaunchers }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hasKeyPolicies = try values.decodeIfPresent(Bool.self, forKey: .hasKeyPolicies) ?? false
        keyNames = try values.decodeIfPresent([Int: String].self, forKey: .keyNames) ?? [:]
        generation = try values.decode(UUID.self, forKey: .generation)
        publicKeys = try values.decode([String: String].self, forKey: .publicKeys)
        if values.contains(.keyCount) {
            keyCount = try values.decode(Int.self, forKey: .keyCount)
            launcherSlots = try values.decode([String: Int].self, forKey: .launcherSlots)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let alternate = try legacy.decode(Set<String>.self, forKey: .alternateLaunchers)
            launcherSlots = Dictionary(uniqueKeysWithValues: alternate.map { ($0, 2) })
            keyCount = alternate.isEmpty ? 1 : 2
        }
        guard keyCount >= 0, keyCount < Int.max, launcherSlots.values.allSatisfy({ $0 >= 1 && $0 <= keyCount }) else {
            throw DecodingError.dataCorruptedError(forKey: .keyCount, in: values, debugDescription: "Invalid GPG key slots.")
        }
    }
    public func displayName(for slot: Int) -> String {
        let name = keyNames[slot] ?? "Key \(slot)"
        return slot == 1 ? name + " (default)" : name
    }
    public mutating func rename(slot: Int, to value: String) throws {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slot > 0, slot <= keyCount, name.count <= 64,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AuthorizationFailure("Choose an existing key and a single-line name of up to 64 characters.")
        }
        keyNames[slot] = name.isEmpty ? nil : name
    }
    public static func gateID(_ slot: Int) -> String { slot == 1 ? "gpg" : "gpg/\(slot)" }

    public func migratedPolicy(for slot: Int, legacy: GateConfiguration, listed: Set<String>) -> GateConfiguration {
        var scoped = legacy
        scoped.launchers = legacy.launchers.filter { self.slot(for: [$0.key]) == slot }
        for (id, assigned) in launcherSlots where assigned == slot && scoped.launchers[id] == nil && !listed.contains(id) {
            scoped.launchers[id] = LauncherRule(access: nil, runtime: .hardened)
        }
        return scoped
    }

    public static func firstMatchingSlot(requirements: [String], memberships: [Int: Set<String>]) -> Int {
        memberships.compactMap { slot, ids in ids.isDisjoint(with: requirements) ? nil : slot }.min() ?? 1
    }

    // Git passes its committer identity to -u when no signing key was specified.
    public static func requestedFingerprint(_ arguments: [String]) throws -> String? {
        var selector: String?
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            index += 1
            var value: String
            if arg.hasPrefix("--local-user=") {
                value = String(arg.dropFirst("--local-user=".count))
            } else {
                let suffix: Substring
                if arg == "--local-user" { suffix = "" }
                else if arg.hasPrefix("-"), !arg.hasPrefix("--"), let u = arg.firstIndex(of: "u"),
                        arg.dropFirst()[..<u].allSatisfy({ "bsa".contains($0) }) {
                    suffix = arg[arg.index(after: u)...]
                } else { continue }
                if suffix.isEmpty {
                    guard index < arguments.count else { throw AuthorizationFailure("Missing Git signing key.") }
                    value = arguments[index]; index += 1
                } else { value = String(suffix) }
            }
            guard selector == nil else { throw AuthorizationFailure("Specify one Git signing key.") }
            if value.hasPrefix("0x") { value.removeFirst(2) }
            selector = value
        }
        guard let selector else { return nil }
        if selector.contains(" <"), selector.hasSuffix(">") { return nil }
        guard [40, 64].contains(selector.utf8.count), selector.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw AuthorizationFailure("Specify the full primary OpenPGP fingerprint for the signing key.")
        }
        return selector.uppercased()
    }
    public static func account(_ slot: Int) -> String {
        "BRU_GPG_PRIVATE_KEY_\(slot)"
    }
    public static func slot(forAccount name: String) -> Int? {
        let prefix = "BRU_GPG_PRIVATE_KEY_"
        guard name.hasPrefix(prefix), let slot = Int(name.dropFirst(prefix.count)),
              slot >= 1, slot < Int.max, name == account(slot) else { return nil }
        return slot
    }
    public func slot(for requirements: [String]) -> Int {
        for requirement in requirements {
            if let slot = launcherSlots[requirement] { return slot }
        }
        return 1
    }
}
public struct GPGSnapshot: Codable, Sendable {
    public var launcherCounts: [Int: Int]?
    public var fingerprint: String?
    public var configuration: GPGConfiguration
    public var launchers: [String: String]
    public var error: String?
    public init(configuration: GPGConfiguration, launchers: [String: String], error: String?) {
        self.configuration = configuration; self.launchers = launchers; self.error = error
    }
}
public struct GPGEdit: Codable, Sendable {
    public var generation: UUID
    public var action: String
    public var slot: Int
    public var name: String
    public var email: String
    public var credential: GPGCredential?
    public var launcher: String?
    public init(generation: UUID, action: String, slot: Int, name: String = "", email: String = "", credential: GPGCredential? = nil, launcher: String? = nil) {
        self.generation = generation; self.action = action; self.slot = slot
        self.name = name; self.email = email; self.credential = credential; self.launcher = launcher
    }
}
public func isGPGSigningInvocation(_ args: [String]) -> Bool {
    args.contains { $0 == "--sign" || $0 == "--detach-sign" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("s")) }
}
