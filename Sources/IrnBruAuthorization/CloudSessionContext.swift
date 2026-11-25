import Foundation

public struct CloudSessionContext: Decodable, Sendable {
    public let profile: String

    public func key(for tool: CredentialTool) throws -> String {
        guard tool == .az && profile == "AzureCloud" || tool.usesCloudSession && tool != .az &&
                profile.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,119}/) != nil else {
            throw AuthorizationFailure("Invalid cloud credential profile.")
        }
        return tool.rawValue.uppercased() + "_" + profile.utf8.map { String(format: "%02X", $0) }.joined()
    }

    public static func profile(forKey key: String) -> String? {
        let parts = key.split(separator: "_", maxSplits: 1)
        guard parts.count == 2, let tool = CredentialTool(rawValue: parts[0].lowercased()) else { return nil }
        let hex = Array(parts[1].utf8)
        guard hex.count.isMultiple(of: 2), hex.count <= 240 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let byte = UInt8(String(decoding: hex[index...index+1], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard let name = String(bytes: bytes, encoding: .utf8), (try? Self(profile: name).key(for: tool)) == key else { return nil }
        return name
    }

    public static func classify(_ args: [String], tool: CredentialTool) -> SecretGateRequestClassification {
        switch (tool, args) {
        case (.az, ["group", "list"]), (.az, ["account", "show"]), (.doctl, ["account", "get"]),
             (.doctl, ["compute", "droplet", "list"]): .readOnly
        case (.railway, ["whoami"]), (.supabase, ["projects", "list"]): .readOnly
        case (.firebase, ["login:ci"]), (.railway, ["variables"]): .secretDump
        case (.az, ["account", "get-access-token"]), (.doctl, ["auth", "token"]): .secretDump
        default: .unknown
        }
    }
}
