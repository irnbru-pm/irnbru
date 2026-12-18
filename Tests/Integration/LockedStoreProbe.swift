@testable import IrnBruAuthorization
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
        try checkGrants("unlocked")
        for elapsed in 1...180 {
            Thread.sleep(forTimeInterval: 1)
            if controlStatus() != errSecInteractionNotAllowed {
                if elapsed % 30 == 0 { snapshot() }
                continue
            }
            report("When Unlocked read refused at \(elapsed)s")
            try checkGrants("locked")
            guard controlStatus() == errSecInteractionNotAllowed else { throw AuthorizationFailure("Lock ended") }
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

// Exercise the same request, gate, temporary window and final transaction types as
// ToolApprovals. Only launcher evidence and the once-only decision are synthetic.
extension LockedStoreProbe {
    static func checkGrants(_ phase: String) throws {
        let key = "GH_TOKEN_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let credentials = VaultStore()
        let original = CredentialValue(value: "fixture")
        let bytes = try JSONEncoder().encode(original)
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: VaultStore.CredentialService.general.rawValue,
            kSecAttrAccount as String: key,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessGroup as String: VaultStore.accessGroup,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: bytes
        ]
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw AuthorizationFailure("Cannot seed guest account")
        }
        defer { try? credentials.delete(key) }
        let process = try ProcessExecution.capture(getpid())
        let launcher = VerifiedLauncher(execution: process, identifier: "fixture", requirement: "fixture", runtime: .hardened, name: "Fixture")
        let policy = GateConfiguration(defaultAccess: .readOnly)
        func request(_ op: CredentialOperation, _ args: [String], revision: UUID) throws -> CredentialRequest {
            let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(),
                ancestors: [], launchers: [launcher], arguments: args, workingDirectory: "/")
            return try CredentialRequest(operation: op, key: key, credentialRevision: revision,
                evidence: evidence, proposedValue: op == .save ? "changed" : nil)
        }
        func scope(_ request: CredentialRequest) throws -> ApprovalWindowScope {
            var scope = ApprovalWindowScope(launcher: launcher, gate: "gh", policyRevision: policy.revision,
                machineRevision: nil, launcherSettingsRevision: nil, task: nil, classification: request.classification,
                credential: key, credentialRevision: request.credentialRevision, awsChain: nil, destinations: [])
            try scope.bindOperation(request)
            return scope
        }
        func current() throws -> CredentialValue {
            guard let data = try credentials.read(key) else { throw AuthorizationFailure("Missing fixture") }
            return try JSONDecoder().decode(CredentialValue.self, from: data)
        }
        func fulfill(_ request: CredentialRequest, policyRevision: UUID) throws -> String? {
            try AuthorizationTransaction.fulfill(request: request, cancellation: RequestCancellation(),
                expectedPolicyRevision: policy.revision, currentPolicyRevision: { policyRevision },
                currentCredentialRevision: { try current().revision }, validateExecution: {}, perform: {
                    switch request.operation {
                    case .use: return try current().value
                    case .save:
                        try credentials.write(JSONEncoder().encode(CredentialValue(value: request.proposedValue!)), account: key)
                    case .delete: try credentials.delete(key)
                    }
                    return nil
                })
        }
        let args = ["pr", "list"]
        let read = try request(.use, args, revision: original.revision)
        let readScope = try scope(read)
        var windows = ApprovalWindows()
        guard policy.decision(for: read) == .allow, windows.open(readScope, title: "Fixture"),
              windows.allows(readScope), try fulfill(read, policyRevision: policy.revision) == original.value else {
            throw AuthorizationFailure("Read control failed: \(policy.evaluation(for: read))")
        }
        for op in [CredentialOperation.save, .delete] {
            for command in [args, ["auth", op == .save ? "login" : "logout"]] {
                let mutation = try request(op, command, revision: original.revision)
                let candidate = try scope(mutation)
                guard GateConfiguration.levels.allSatisfy({
                    GateConfiguration(defaultAccess: $0).decision(for: mutation) == .approvalRequired
                }), !windows.allows(candidate), !windows.open(candidate, title: "Mutation"),
                try credentials.read(key) == bytes else { throw AuthorizationFailure("Unexpected mutation access") }
            }
        }
        let save = try request(.save, ["auth", "login"], revision: original.revision)
        let stale = try request(.delete, ["auth", "logout"], revision: original.revision)
        func reject(_ mutation: CredentialRequest, revision: UUID) throws {
            do { _ = try fulfill(mutation, policyRevision: revision) }
            catch let error as AuthorizationFailure where error.localizedDescription == "The credential or gate changed during approval." { return }
            throw AuthorizationFailure("Stale approval accepted")
        }
        try reject(save, revision: UUID())
        guard try credentials.read(key) == bytes else { throw AuthorizationFailure("Stale save succeeded") }
        _ = try fulfill(save, policyRevision: policy.revision)
        try reject(stale, revision: policy.revision)
        let changed = try current()
        guard changed.value == "changed", changed.revision != original.revision,
              try !windows.allows(scope(request(.use, args, revision: changed.revision))) else {
            throw AuthorizationFailure("Revision change failed")
        }
        _ = try fulfill(request(.delete, ["auth", "logout"], revision: changed.revision), policyRevision: policy.revision)
        guard try credentials.read(key) == nil else { throw AuthorizationFailure("Approved delete failed") }
        FileHandle.standardOutput.write(Data("\(phase) grants passed\n".utf8))
    }
}
