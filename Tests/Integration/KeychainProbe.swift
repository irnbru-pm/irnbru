import Foundation

@main enum KeychainProbe {
    static func main() {
        let mode = CommandLine.arguments[1]
        let account = CommandLine.arguments[2]
        if mode == "seed-aws" || mode == "delete-aws" {
            let store = VaultStore(), key = "AWS_PROFILE_64656661756C74"
            let fixture = "{\"accessKeyID\":\"AV5_SYNTHETIC_INVALID\",\"secretAccessKey\":\"av5-synthetic-not-a-real-secret\"}"
            do {
                if mode == "seed-aws" {
                    guard try store.read(key) == nil else { throw AuthorizationFailure("AWS credential exists; refusing replacement.") }
                    try store.write(JSONEncoder().encode(CredentialValue(value: fixture)), account: key)
                } else if let data = try store.read(key) {
                    guard try JSONDecoder().decode(CredentialValue.self, from: data).value == fixture else { throw AuthorizationFailure("Refusing to remove a non-fixture AWS credential.") }
                    try store.delete(key)
                }
                print("AWS fixture \(mode): passed"); return
            } catch { print(error.localizedDescription); exit(1) }
        }
        if mode == "seed-gh" || mode == "delete-gh" {
            let store = VaultStore()
            let key = "GH_TOKEN_AV5_INTEGRATION_INVALID_SYNTHETIC"
            let fixture = "av5-synthetic-integration-token-not-a-real-credential"
            do {
                if mode == "seed-gh" {
                    guard try store.read(key) == nil else { throw AuthorizationFailure("Fixture already exists; refusing replacement.") }
                    try store.write(JSONEncoder().encode(CredentialValue(value: fixture)), account: key)
                } else {
                    for candidate in [key, "GH_TOKEN_AV5_INTEGRATION_INVALID"] {
                        if let data = try store.read(candidate) {
                            guard try JSONDecoder().decode(CredentialValue.self, from: data).value == fixture else { throw AuthorizationFailure("Refusing to remove a non-fixture credential.") }
                            try store.delete(candidate)
                        }
                    }
                }
                print("GitHub fixture \(mode): passed"); return
            } catch { print(error.localizedDescription); exit(1) }
        }
        let store = VaultStore(service: "dev.mxcl.irnbru.signing-validation")
        let sentinel = Data("Synthetic AV5 signing validation value".utf8)
        do {
            switch mode {
            case "write": try store.write(sentinel, account: account)
            case "read": guard try store.read(account) == sentinel else { exit(2) }
            case "delete": try store.delete(account)
            case "absent": guard try store.read(account) == nil else { exit(3) }
            case "reject":
                _ = try store.read(account)
                print("ERROR: unentitled process was allowed to query the private group"); exit(4)
            default: exit(5)
            }
            print("Keychain \(mode): passed")
        } catch {
            if mode == "reject", error.localizedDescription.contains("-34018") {
                print("Unentitled role rejected by Keychain"); return
            }
            print("Keychain validation failed: \(error.localizedDescription)"); exit(1)
        }
    }
}
