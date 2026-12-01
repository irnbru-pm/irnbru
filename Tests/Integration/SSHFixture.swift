import Foundation

// Uses a fixed disposable identity and refuses to overwrite any existing catalog.
@main enum SSHFixture {
    static let id = "C1179583-151C-4F4F-9457-160EBA182D48"
    static func main() throws {
        let store = VaultStore(service: sshAgentConfigurationService), secrets = VaultStore()
        let policies = VaultStore(service: "dev.mxcl.irnbru.gate-policy")
        let key = sshCredentialSecretName + "_" + id, gate = "ssh-agent/AV_SSH_CREDENTIAL_" + id
        if CommandLine.arguments[1] == "seed" {
            guard try store.read("configuration") == nil, try secrets.read(key) == nil, try policies.read(gate) == nil else { throw AuthorizationFailure("Refusing to overwrite existing SSH state.") }
            let data = try FileHandle.standardInput.readToEnd() ?? Data()
            let input = try JSONDecoder().decode([String: String].self, from: data)
            let credential = SSHAgentCredential(id: id, name: "IrnBru disposable integration fixture", publicKey: input["public"]!)
            try secrets.write(JSONEncoder().encode(CredentialValue(value: input["credential"]!)), account: key)
            let policy: [String: Any] = ["revision": UUID().uuidString, "defaultAccess": "fullIncludingSecretDumps", "launchers": [:], "requireTouchID": false]
            try policies.write(JSONSerialization.data(withJSONObject: policy), account: gate)
            try store.write(JSONEncoder().encode(SSHAgentConfiguration(enabled: true, credentials: [credential])), account: "configuration")
        } else {
            guard let data = try store.read("configuration") else { return }
            let config = try JSONDecoder().decode(SSHAgentConfiguration.self, from: data)
            guard config.credentials.count == 1, config.credentials[0].id == id,
                  config.credentials[0].name == "IrnBru disposable integration fixture" else { throw AuthorizationFailure("Refusing to delete non-fixture SSH state.") }
            if CommandLine.arguments[1] == "require-approval" {
                let policy: [String: Any] = ["revision": UUID().uuidString, "defaultAccess": "noAccess", "launchers": [:], "requireTouchID": false]
                try policies.write(JSONSerialization.data(withJSONObject: policy), account: gate)
                print("SSH fixture now requires approval"); return
            }
            try store.delete("configuration"); try secrets.delete(key); try policies.delete(gate)
        }
        print("SSH fixture operation passed")
    }
}
