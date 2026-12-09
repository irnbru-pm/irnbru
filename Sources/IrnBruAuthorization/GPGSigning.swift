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
    public var migratedAutomaticSigning: Bool?
    public var hasKeyPolicies = false
    // Highest allocated slot. Slots are never reused because launcher rules refer to them.
    public var keyCount = 0
    public var pendingDeletion: Int?
    public private(set) var deletedSlots: Set<Int> = []
    public var keySlots: [Int] { (0..<keyCount).map { $0 + 1 }.filter { !deletedSlots.contains($0) } }

    public func containsKey(_ slot: Int) -> Bool {
        slot > 0 && slot <= keyCount && !deletedSlots.contains(slot)
    }

    public mutating func removeKey(_ slot: Int) throws {
        guard containsKey(slot) else { throw AuthorizationFailure("Unknown GPG key.") }
        pendingDeletion = slot
        deletedSlots.insert(slot)
        keyNames[slot] = nil
        publicKeys[Self.account(slot)] = nil
        launcherSlots = launcherSlots.filter { $0.value != slot }
    }

    public var launcherSlots: [String: Int] = [:]
    public var publicKeys: [String: String] = [:]
    public init() {}

    private enum CodingKeys: CodingKey { case generation, migratedAutomaticSigning, hasKeyPolicies, keyNames, keyCount, deletedSlots, pendingDeletion, launcherSlots, publicKeys }
    private enum LegacyKeys: CodingKey { case alternateLaunchers }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        migratedAutomaticSigning = try values.decodeIfPresent(Bool.self, forKey: .migratedAutomaticSigning)
        hasKeyPolicies = try values.decodeIfPresent(Bool.self, forKey: .hasKeyPolicies) ?? false
        keyNames = try values.decodeIfPresent([Int: String].self, forKey: .keyNames) ?? [:]
        deletedSlots = try values.decodeIfPresent(Set<Int>.self, forKey: .deletedSlots) ?? []
        pendingDeletion = try values.decodeIfPresent(Int.self, forKey: .pendingDeletion)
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
        guard keyCount >= 0, keyCount < Int.max,
              deletedSlots.allSatisfy({ $0 >= 1 && $0 <= keyCount }),
              pendingDeletion.map(deletedSlots.contains) ?? true,
              launcherSlots.values.allSatisfy({ $0 >= 1 && $0 <= keyCount }) else {
            throw DecodingError.dataCorruptedError(forKey: .keyCount, in: values, debugDescription: "Invalid GPG key slots.")
        }
    }
    public func displayName(for slot: Int) -> String {
        keyNames[slot] ?? "Key \(slot)"
    }
    public mutating func rename(slot: Int, to value: String) throws {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard containsKey(slot), name.count <= 64,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AuthorizationFailure("Choose an existing key and a single-line name of up to 64 characters.")
        }
        keyNames[slot] = name.isEmpty ? nil : name
    }
    public static func gateID(_ slot: Int) -> String { slot == 1 ? "gpg" : "gpg/\(slot)" }

    public func migrateAutomaticAssignments(into settings: inout LauncherSettings, policies: [Int: GateConfiguration]) {
        var seen = Set<String>()
        for slot in policies.keys.sorted() {
            guard let policy = policies[slot] else { continue }
            for (id, rule) in policy.launchers where seen.insert(id).inserted {
                guard policy.defaultDenial == nil, rule.denial == nil, rule.access == .readOnlyAndLocalWrites else { continue }
                var prefs = settings.launchers[id] ?? LauncherPreferences(name: id, path: "")
                if settings.launchers[id] == nil { prefs.listedTools = [] }
                prefs.automaticSigningSlot = hasKeyPolicies ? slot : launcherSlots[id] ?? 1
                settings.launchers[id] = prefs
            }
            // A listed launcher on an earlier key shadowed explicit rules on later keys.
            let gate = Self.gateID(slot)
            seen.formUnion(settings.launchers.compactMap { $0.value.toolReferences.contains(gate) ? $0.key : nil })
        }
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

}
public struct GPGSigningSelection: Equatable, Sendable {
    public let slot: Int
    public let automaticSigner: String?
    public let requiresLauncherReview: Bool

    public init(requestedSlot: Int?, launcherIDs: [String], settings: LauncherSettings, defaultSlot: Int = 1,
                reviewLauncherIDs: [String] = []) {
        let launcher = launcherIDs.first { settings.launchers[$0]?.automaticSigningSlot != nil }
        let assigned = launcher.flatMap { settings.launchers[$0]?.automaticSigningSlot }
        let reviewSlot = reviewLauncherIDs.lazy.compactMap { settings.launchers[$0]?.automaticSigningSlot }.first
        slot = requestedSlot ?? assigned ?? reviewSlot ?? defaultSlot
        automaticSigner = assigned == slot ? launcher : nil
        requiresLauncherReview = assigned == nil && reviewSlot == slot
    }

    package init(requestedSlot: Int?, launchers: [VerifiedLauncher], evidence: ExecutionEvidence, defaultSlot: Int) {
        let automatic = launchers.prefix(while: { $0.execution == launchers.first?.execution })
        let review = launchers.dropFirst(automatic.count).map(\.requirement)
        self.init(requestedSlot: requestedSlot, launcherIDs: automatic.map(\.requirement), settings: evidence.settings,
                  defaultSlot: defaultSlot, reviewLauncherIDs: review + [evidence.gpgReviewLauncher?.requirement].compactMap { $0 })
    }
}
public struct GPGSnapshot: Codable, Sendable {
    public var storage: [Int: SecretSummary]?
    public var fingerprints: [Int: String] = [:]
    public var configuration: GPGConfiguration
    public var launchers: [String: String]
    public init(configuration: GPGConfiguration, launchers: [String: String]) {
        self.configuration = configuration; self.launchers = launchers
    }
}
public struct GPGEdit: Codable, Sendable {
    public var generation: UUID
    public var action: String
    public var slot: Int
    public var name: String
    public var email: String
    public var credential: GPGCredential?
    public init(generation: UUID, action: String, slot: Int, name: String = "", email: String = "", credential: GPGCredential? = nil) {
        self.generation = generation; self.action = action; self.slot = slot
        self.name = name; self.email = email; self.credential = credential
    }
}
public func isGPGSigningInvocation(_ args: [String]) -> Bool {
    args.contains { $0 == "--sign" || $0 == "--detach-sign" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("s")) }
}
