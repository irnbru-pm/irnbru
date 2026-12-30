import Foundation
import Testing
import IrnBruAuthorization

private func script(_ manifest: String, shebang: String = "#!/bin/sh") -> Data {
    Data("\(shebang)\n\n# --- irnbru\n\(manifest)\n# ---\nprintf '%s\\n' \"$@\"\n".utf8)
}

@Test(arguments: ["bru", "av"]) func ordinaryAndRunnerShebangsHaveIdenticalDeclarations(_ command: String) throws {
    let manifest = "# policies:\n#   gh: write\n#   aws: read-only\n#   gpg: sign"
    let plain = try ScriptDeclaration(contents: script(manifest))
    let direct = try ScriptDeclaration(contents: script(manifest, shebang: "#!/opt/bru/bin/\(command) run -- /bin/sh"))
    #expect(plain == direct)
    #expect(plain.allows(gate: "gh", classification: .mutating))
    #expect(!plain.allows(gate: "aws", classification: .mutating))
    #expect(plain.allows(gate: "gpg", classification: .localWrite))
    #expect(!plain.allows(gate: "gh", classification: .secretDump))
}

@Test(arguments: [
    "# policies:\n#   gh: write\n#   gh: full",
    "# policies:\n#   brew: write",
    "# policies:\n#   ssh-agent: read-only",
    "# policies:\n#   ssh-agent/invalid: authenticate",
    "# policies:\n#   aws: local-write",
    "# policies:\n#   gpg-signing: write",
    "# policies:\n#   gh: whatever",
    "# policies:\n#   secret/NAME: write",
    "# policies:\n#   secret/../NAME: full",
    "# policies:",
    "# policies: { inherit: false }",
    "# policies: {}\n# secrets: [GH_TOKEN]"
]) func invalidDeclarationsFailClosed(_ manifest: String) {
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: script(manifest)) }
}

@Test func declarationCannotBeOmittedOrSmuggled() {
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: Data("#!/bin/sh\necho hello".utf8)) }
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: script("# policies: {}", shebang: "#!/bin/sh -c")) }
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: script("# policies: {}", shebang: "#!/usr/bin/env sh")) }
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: script("# policies: {}") + Data([0])) }
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: Data(repeating: 65, count: blessedScriptMaximumBytes + 1)) }
}

@Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/bru/bin/bash", "/opt/bru/bin/zsh"])
func supportedShellsUseSnapshots(_ shell: String) throws {
    let declaration = try ScriptDeclaration(contents: script("# policies: {}", shebang: "#!" + shell))
    #expect(declaration.usesShellSnapshot)
    #expect(declaration.interpreterWarning == nil)
}

@Test(arguments: ["/opt/bru/bin/python3", "/usr/bin/ruby", "/tmp/bash", "/opt/bru/bin/uv run --script", "/opt/bru/bin/bru run -- /opt/bru/bin/uv"])
func otherInterpretersWarnAndReceiveTheScriptPath(_ shebang: String) throws {
    let declaration = try ScriptDeclaration(contents: script("# policies: {}", shebang: "#!" + shebang))
    #expect(declaration.interpreterWarning != nil)
    let prefix = declaration.interpreter.hasSuffix("/uv") ? ["run", "--script"] : []
    #expect(try declaration.interpreterArguments(["two words"], scriptPath: "/my script") == prefix + ["/my script", "two words"])
}

@Test func nestedCeilingsDoNotLeakLauncherAuthority() throws {
    let read = try ScriptDeclaration(contents: script("# policies:\n#   gh: read-only"))
    let write = try ScriptDeclaration(contents: script("# policies:\n#   gh: write"))
    let empty = try ScriptDeclaration(contents: script("# policies: {}"))
    let inherit = try ScriptDeclaration(contents: script("# policies: { inherit: true }"))
    #expect(ScriptCapabilityDecision.resolve([inherit], gate: "gh", classification: .mutating) == .ordinaryPolicy)
    #expect(ScriptCapabilityDecision.resolve([write, inherit], gate: "gh", classification: .mutating) == .allow)
    #expect(ScriptCapabilityDecision.resolve([read, write], gate: "gh", classification: .mutating) == .approvalRequired)
    #expect(ScriptCapabilityDecision.resolve([write, empty, inherit], gate: "gh", classification: .readOnly) == .approvalRequired)
    #expect(ScriptCapabilityDecision.resolve([write], gate: "aws", classification: .readOnly) == .approvalRequired)
    let full = try ScriptDeclaration(contents: script("# policies:\n#   gh: full"))
    #expect(ScriptCapabilityDecision.resolve([full], gate: "gh", classification: .unknown) == .approvalRequired)
}

@Test(arguments: CredentialTool.allCases.filter { $0 != .keyring })
func declaredCredentialUseNeedsNoLauncherGrant(_ tool: CredentialTool) throws {
    let key = UUID().uuidString
    let gate = tool == .ssh ? "ssh-agent/AV_SSH_CREDENTIAL_" + key : tool.rawValue
    let policy: String
    switch tool {
    case .gpg: policy = "gpg: sign"
    case .ssh: policy = "ssh-agent: authenticate"
    default: policy = tool.rawValue + ": write"
    }
    let grant = try ScriptDeclaration(contents: script("# policies:\n#   \(policy)"))
    let empty = try ScriptDeclaration(contents: script("# policies: {}"))
    func decision(_ scopes: [ScriptDeclaration]) -> ScriptCapabilityDecision {
        .resolve(scopes, gate: gate, classification: tool == .gpg ? .localWrite : .mutating)
    }
    #expect(decision([grant]).allowsAutomatically(ordinaryDecision: .approvalRequired))
    #expect(!decision([grant]).allowsAutomatically(ordinaryDecision: .deny))
    #expect(!decision([grant, empty]).allowsAutomatically(ordinaryDecision: .allow))
    #expect(!decision([]).allowsAutomatically(ordinaryDecision: .approvalRequired))
    #expect(decision([]).allowsAutomatically(ordinaryDecision: .allow))
    #expect(decision([grant]).allowsAutomatically(ordinaryDecision: .approvalRequired, exceedsIntermediaryLimit: true))
    #expect(!decision([grant]).allowsAutomatically(ordinaryDecision: .deny, exceedsIntermediaryLimit: true))
    #expect(!decision([grant, empty]).allowsAutomatically(ordinaryDecision: .allow, exceedsIntermediaryLimit: true))
    #expect(!decision([]).allowsAutomatically(ordinaryDecision: .allow, exceedsIntermediaryLimit: true))
}

@Test func sshCapabilityCoversLegacyKey() throws {
    let declaration = try ScriptDeclaration(contents: script("# policies:\n#   ssh-agent: authenticate"))
    #expect(declaration.allows(gate: "ssh-agent/AV_SSH_CREDENTIAL", classification: .mutating))
    #expect(!declaration.allows(gate: "gpg", classification: .localWrite))
}

@Test func keySpecificSSHCapabilityIsBoundToOneKey() throws {
    let key = "ssh-agent/" + UUID().uuidString
    let declaration = try ScriptDeclaration(contents: script("# policies:\n#   \(key): authenticate"))
    #expect(declaration.allows(gate: key, classification: .mutating))
    #expect(declaration.allows(gate: key.replacingOccurrences(of: "ssh-agent/", with: "ssh-agent/AV_SSH_CREDENTIAL_"), classification: .mutating))
    #expect(!declaration.allows(gate: "ssh-agent/" + UUID().uuidString, classification: .mutating))
}

@Test func contentAndCanonicalPathAreBound() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("script.sh").path
    let contents = script("# policies: {}")
    try contents.write(to: URL(fileURLWithPath: path))
    let blessing = try ScriptBlessing(path: path, contents: contents, endorsedLaunchers: ["specific-launcher": .hardened])
    try blessing.validateFile()
    let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
    #expect(try PropertyListDecoder().decode(ScriptBlessing.self, from: encoder.encode(blessing)) == blessing)
    try (contents + Data("echo changed\n".utf8)).write(to: URL(fileURLWithPath: path))
    #expect(throws: (any Error).self) { try blessing.validateFile() }
    let link = directory.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
    #expect(throws: (any Error).self) { try readBlessedScript(path: link) }
    #expect(throws: (any Error).self) { try readBlessedScript(path: directory.path) }
}

@Test func reblessingOnlyReplacesChangedContentAndKeepsReviewedEndorsements() throws {
    let path = "/script.sh"
    let contents = script("# policies: {}")
    let old = try ScriptBlessing(path: path, contents: contents, endorsedLaunchers: ["terminal": .hardened])
    let addition: [String: LauncherRuntimeRequirement] = ["editor": .hardened]
    let unchanged = try ScriptBlessing.replacement(at: path, contents: contents, existing: old) {
        throw AuthorizationFailure("Identical bytes should return before resolving endorsements.")
    }
    #expect(unchanged == nil)
    let replacement = try ScriptBlessing.replacement(at: path, contents: contents + Data("echo changed\n".utf8),
                                                     existing: old) { addition }
    let updated = try #require(replacement)
    #expect(updated.revision != old.revision)
    #expect(updated.digest != old.digest)
    #expect(updated.endorsedLaunchers == ["terminal": .hardened, "editor": .hardened])
}

@Test func removingScriptLauncherPreservesOtherEndorsementsAndReviewedBytes() throws {
    let original = try ScriptBlessing(path: "/script", contents: script("# policies: {}"),
                                      endorsedLaunchers: ["terminal": .hardened, "editor": .hardened])
    let updated = try original.removingEndorsement("editor")
    #expect(updated.revision != original.revision)
    #expect(updated.endorsedLaunchers == ["terminal": .hardened])
    #expect(updated.contents == original.contents)
    #expect(throws: AuthorizationFailure.self) { try updated.removingEndorsement("editor") }
}

@Test func endorsementRequiresTheReviewedRuntimeProtection() throws {
    let blessing = try ScriptBlessing(path: "/script", contents: script("# policies: {}"), endorsedLaunchers: ["launcher": .hardened])
    #expect(blessing.endorses(requirement: "launcher", runtime: .hardened))
    #expect(!blessing.endorses(requirement: "sibling", runtime: .hardened))
    #expect(!blessing.endorses(requirement: "launcher", runtime: .hardenedWithLibraryValidationDisabled))
    #expect(!blessing.endorses(requirement: "launcher", runtime: .hardenedRuntimeMissing))
}

@Test func fifoIsRejectedWithoutWaitingForAWriter() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    #expect(mkfifo(path, 0o600) == 0)
    defer { unlink(path) }
    #expect(throws: (any Error).self) { try readBlessedScript(path: path) }
}

@Test func legacyScriptHeaderIsRejected() throws {
    let current = script("# policies:\n#   gh: read-only")
    let legacy = Data(String(decoding: current, as: UTF8.self).replacingOccurrences(of: "# --- irnbru", with: "# --- automic-vault").utf8)
    #expect(throws: AuthorizationFailure.self) { try ScriptDeclaration(contents: legacy) }
}

@Test func disclosureRequiresTheExactNamedSecretInEachCeiling() throws {
    let named = try ScriptDeclaration(contents: script("# secrets:\n#   - APPLE_PASSWORD"))
    let other = try ScriptDeclaration(contents: script("# secrets:\n#   - OTHER"))
    #expect(ScriptCapabilityDecision.resolve([], gate: "secret/APPLE_PASSWORD", classification: .secretDump) != .allow)
    #expect(ScriptCapabilityDecision.resolve([named], gate: "secret/APPLE_PASSWORD", classification: .secretDump) == .allow)
    #expect(ScriptCapabilityDecision.resolve([named, other], gate: "secret/APPLE_PASSWORD", classification: .secretDump) != .allow)
}

@Test func manifestSeparatesPoliciesAndNamedSecrets() throws {
    let policies = "# policies:\n#   gh: write"
    let secrets = "# secrets:\n#   - APPLE_PASSWORD"
    let combined = try ScriptDeclaration(contents: script(policies + "\n" + secrets))
    #expect(try ScriptDeclaration(contents: script(secrets + "\n" + policies)) == combined)
    #expect(combined.allows(gate: "gh", classification: .mutating))
    #expect(!combined.allows(gate: "gh", classification: .secretDump))
    #expect(combined.allows(gate: "secret/APPLE_PASSWORD", classification: .secretDump))
    #expect(!combined.allows(gate: "secret/OTHER", classification: .secretDump))
    let old = "# capabilities:\n#   gh: write\n#   secret/APPLE_PASSWORD: full"
    #expect(throws: AuthorizationFailure.self) { try ScriptDeclaration(contents: script(old)) }
}

@Test(arguments: [
    "# policies: {}\n# tools:\n#   - gh", "# secrets:\n#   - A\n#   - A",
    "# policies: {}\n# policies: {}", "# policies:\n#   secret/A: full",
    "# secrets:\n#   - ../A", "# capabilities: {}\n# secrets:\n#   - A",
    "# secrets:\n#   - A\n# policies: { inherit: true }",
]) func invalidManifestSectionsAreRejected(_ text: String) {
    #expect(throws: (any Error).self) { try ScriptDeclaration(contents: script(text)) }
}

@Test func scriptLauncherChoicesRespectSavedAndLegacyRuntimeSettings() throws {
    let settings = try JSONDecoder().decode(LauncherSettings.self, from: Data(#"{"launchers":{}}"#.utf8))
    let protected = "bru-path:/opt/bru/bin/example"
    var snapshot = LauncherSettingsSnapshot(settings: settings, known: ["app": "Legacy", protected: "Example"], legacyDetached: [])
    snapshot.legacyLibraries = ["app"]
    #expect(snapshot.scriptRuntime(for: "missing") == nil)
    #expect(snapshot.scriptRuntime(for: protected) == .protectedInstallation)
    #expect(snapshot.scriptRuntime(for: "app") == .hardenedAllowingLibraryValidationDisabled)
    var preferences = LauncherPreferences(name: "Configured", path: "/Applications/Example.app")
    preferences.allowLibraryValidationDisabled = false
    snapshot.settings.launchers["app"] = preferences
    #expect(snapshot.launcherNames["app"] == "Configured")
    #expect(snapshot.scriptRuntime(for: "app") == .hardened)
    snapshot.settings.launchers["app"]?.allowLibraryValidationDisabled = true
    snapshot.legacyLibraries = []
    #expect(snapshot.scriptRuntime(for: "app") == .hardenedAllowingLibraryValidationDisabled)
}

@Test func addingScriptLauncherPreservesEarlierEndorsementsAndReviewedBytes() throws {
    let original = try ScriptBlessing(path: "/script", contents: script("# policies:\n#   gh: write"),
                                      endorsedLaunchers: ["first": .hardened])
    let updated = try original.endorsing("second", runtime: .protectedInstallation)
    #expect(updated.path == original.path)
    #expect(updated.contents == original.contents)
    #expect(updated.declaration == original.declaration)
    #expect(updated.revision != original.revision)
    #expect(updated.endorses(requirement: "first", runtime: .hardened))
    #expect(updated.endorses(requirement: "second", runtime: .protectedInstallation))
    #expect(!updated.endorses(requirement: "second", runtime: .hardened))
}

@Test func keyringGrantsBindDisclosureToOneEntry() throws {
    let grant = try ScriptDeclaration(contents: script("# secrets:\n#   - keyring/deploy/production"))
    let entry = try #require(KeyringEntry(service: "deploy", account: "production"))
    #expect(ScriptCapabilityDecision.resolve([grant], gate: entry.grant, classification: .secretDump) == .allow)
    #expect(ScriptCapabilityDecision.resolve([grant], gate: "keyring/deploy/test", classification: .secretDump) == .approvalRequired)
    #expect(entry.matches(.use, arguments: ["get", "deploy", "production"]))
    #expect(!entry.matches(.delete, arguments: ["get", "deploy", "production"]))
    #expect(!entry.matches(.use, arguments: ["get", "deploy", "test"]))
    for invalid in ["keyring", "keyring/deploy/*", "keyring/deploy/a/b", "keyring//user", "keyring/../user"] {
        #expect(!KeyringEntry.validGrant(invalid))
    }
}

@Test(arguments: [
    "gpg-signing: local-write", "gpg: local-write", "gpg: full", "gpg: write",
    "git-ssh: read-only", "git-ssh: write", "git-ssh: trusted", "git-ssh: sign",
    "ssh-agent: trusted", "ssh-agent: write", "ssh-agent: sign", "ssh-agent: full",
    "ssh-agent/\(UUID().uuidString): trusted", "gh: trusted", "aws: trusted",
    "gh: sign", "gh: push", "gh: authenticate", "aws: fetch"
])
func scriptActionsAreSpecificToTheirTool(_ policy: String) {
    #expect(throws: AuthorizationFailure.self) {
        try ScriptDeclaration(contents: script("# policies:\n#   " + policy))
    }
}

@Test func reviewDescribesSigningPushAndEachAuthenticationKey() throws {
    let key = UUID().uuidString
    let declaration = try ScriptDeclaration(contents: script("""
    # policies:
    #   gpg: sign
    #   git-ssh: push
    #   ssh-agent: authenticate
    #   ssh-agent/\(key): authenticate
    #   gh: write
    """))
    let rows = Dictionary(uniqueKeysWithValues: declaration.reviewedPermissions.map { ($0.id, $0.access) })
    #expect(rows["gpg"] == "Sign with the selected key")
    #expect(rows["git-ssh"]?.contains("force pushes and ref deletion") == true)
    #expect(rows["ssh-agent"]?.contains("any enrolled key") == true)
    #expect(rows["ssh-agent/" + key]?.contains(key) == true)
    #expect(rows["gh"] == "Read and write")
    #expect(declaration.allows(gate: "gpg/default", classification: .localWrite))
    #expect(!declaration.allows(gate: "gpg/default", classification: .secretDump))
    #expect(!declaration.allows(gate: "gpg/default", classification: .mutating))
}

@Test func obsoleteGrantRequiresFreshReviewAndEndorsement() throws {
    let current = script("# policies:\n#   git-ssh: push")
    let valid = try ScriptBlessing(path: "/script", contents: current, endorsedLaunchers: ["terminal": .hardened])
    var record = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
    record["contents"] = script("# policies:\n#   git-ssh: write").base64EncodedString()
    let obsolete = try JSONDecoder().decode(ScriptBlessing.self, from: JSONSerialization.data(withJSONObject: record))
    #expect(!obsolete.hasValidDeclaration)
    let replacement = try #require(try ScriptBlessing.replacement(at: "/script", contents: current, existing: obsolete))
    #expect(replacement.hasValidDeclaration)
    #expect(replacement.endorsedLaunchers.isEmpty)
    #expect(replacement.revision != obsolete.revision)
}
