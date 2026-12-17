// Run only inside a disposable macOS guest. No existing account is modified.
import Foundation
import Security

@main enum LockedStoreProbe {
    static func main() throws {
        let prefix = "validation-" + UUID().uuidString + "-"
        let store = VaultStore.CredentialService.cf.store
        let background = VaultStore.CredentialService.doctl.store
        let empty = VaultStore.CredentialService.az.store
        guard try [store, background, empty].allSatisfy({ try $0.names().isEmpty }) else {
            throw AuthorizationFailure("Requires empty fixture services in a disposable guest.")
        }
        func group(_ name: String) -> VaultStore.CredentialService {
            name == "backgroundOnly" ? .doctl : .cf
        }
        var created = [String]()
        defer { for name in created { try? group(name).store.delete(prefix + name) } }
        for name in ["control", "background", "edit", "remove", "restricted", "backgroundOnly"] {
            let unlocked = name == "control" || name == "restricted"
            let attributes: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: group(name).rawValue,
                kSecAttrAccount as String: prefix + name,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrAccessGroup as String: VaultStore.accessGroup,
                kSecAttrSynchronizable as String: false,
                kSecAttrAccessible as String: unlocked ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: Data("fixture".utf8)
            ]
            let result = SecItemAdd(attributes as CFDictionary, nil)
            guard result == errSecSuccess else { throw AuthorizationFailure("Fixture creation failed: \(result)") }
            created.append(name)
        }
        func status(_ name: String) -> String {
            do { return try store.read(prefix + name) == nil ? "missing" : "readable" }
            catch { return error.localizedDescription }
        }
        func report(_ event: String) {
            FileHandle.standardOutput.write(Data((event + "\n").utf8))
        }
        func snapshot() {
            report("control=\(status("control")) background=\(status("background"))")
            for (label, service) in [("mixed", store), ("backgroundOnly", background), ("empty", empty)] {
                do { report("\(label)=\(try service.secretSummaries(accountPrefix: prefix).count)") }
                catch { report("\(label)=\(error.localizedDescription)") }
            }
        }
        func controlStatus() -> OSStatus {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: group("control").rawValue,
                kSecAttrAccount as String: prefix + "control",
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrAccessGroup as String: VaultStore.accessGroup,
                kSecReturnData as String: true
            ]
            var data: CFTypeRef?
            return SecItemCopyMatching(query as CFDictionary, &data)
        }
        snapshot()
        guard controlStatus() == errSecSuccess, status("control") == "readable", status("background") == "readable" else { return }
        for elapsed in 1...180 {
            Thread.sleep(forTimeInterval: 1)
            if controlStatus() != errSecInteractionNotAllowed {
                if elapsed % 30 == 0 { snapshot() }
                continue
            }
            report("When Unlocked read refused at \(elapsed)s")
            snapshot()
            do {
                let data = Data("updated".utf8)
                try store.write(data, account: prefix + "edit")
                report("update verified=\(try store.read(prefix + "edit") == data)")
            } catch { report("update=\(error.localizedDescription)") }
            for name in ["remove", "restricted"] {
                do {
                    try store.delete(prefix + name)
                    report("delete \(name)=\(status(name))")
                } catch { report("delete \(name)=\(error.localizedDescription)") }
            }
            snapshot()
            return
        }
        report("Inconclusive: protection class still available")
    }
}
