import Foundation

@main enum KeychainProbe {
    static func main() {
        let mode = CommandLine.arguments[1]
        let account = CommandLine.arguments[2]
        let store = VaultStore(service: "com.automicvault.av5.signing-validation")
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
