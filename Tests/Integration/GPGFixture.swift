import Foundation

@main enum GPGFixture {
    static let marker = UUID(uuidString: "DA7DF487-90A8-47B0-ABFD-885A58B0A45B")!
    static func main() throws {
        let store = VaultStore(service: "com.automicvault.av5.gpg-configuration"), secrets = VaultStore()
        let policies = VaultStore(service: "com.automicvault.av5.gate-policy")
        let key = "AV_GPG_PRIVATE_KEY"
        let action = CommandLine.arguments[1]
        if action == "seed" {
            guard try store.read("configuration") == nil, try secrets.read(key) == nil,
                  try secrets.read("AV_GPG_AGENT_PRIVATE_KEY") == nil, try policies.read("gpg") == nil else { throw AuthorizationFailure("Refusing to overwrite existing GPG state.") }
            let input = try JSONDecoder().decode([String: String].self, from: FileHandle.standardInput.readToEnd() ?? Data())
            var credential = GPGCredential(privateKey: input["private"]!)
            credential.publicKey = input["public"]!
            let value = String(decoding: try JSONEncoder().encode(credential), as: UTF8.self)
            try secrets.write(JSONEncoder().encode(CredentialValue(value: value)), account: key)
            var config = GPGConfiguration(); config.generation = marker
            try store.write(JSONEncoder().encode(config), account: "configuration")
            try policy(policies, allow: true)
        } else {
            guard let data = try store.read("configuration") else { return }
            let config = try JSONDecoder().decode(GPGConfiguration.self, from: data)
            guard config.generation == marker else { throw AuthorizationFailure("Refusing to modify non-fixture GPG state.") }
            if action == "require-approval" { try policy(policies, allow: false); return }
            guard action == "cleanup" else { throw AuthorizationFailure("Unknown fixture action.") }
            try store.delete("configuration"); try secrets.delete(key); try policies.delete("gpg")
        }
        print("GPG fixture operation passed")
    }
    static func policy(_ store: VaultStore, allow: Bool) throws {
        let policy: [String: Any] = ["revision": UUID().uuidString, "defaultAccess": allow ? "readOnlyAndLocalWrites" : "noAccess", "launchers": [:], "requireTouchID": false]
        try store.write(JSONSerialization.data(withJSONObject: policy), account: "gpg")
    }
}
