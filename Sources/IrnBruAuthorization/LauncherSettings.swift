import AppKit
import Darwin
import Foundation
import Security
import Synchronization

private typealias ValidateSealedResource = @convention(c) (
    SecStaticCode,
    CFURL,
    UInt32,
    UnsafeMutablePointer<Unmanaged<CFError>?>?
) -> OSStatus

// Without targeted seal validation, nested executables keep their independent identities.
private let validateSealedResource: ValidateSealedResource? = {
    guard let handle = dlopen(nil, RTLD_LAZY),
          let symbol = dlsym(handle, "SecStaticCodeValidateResourceWithErrors")
    else { return nil }
    return unsafeBitCast(symbol, to: ValidateSealedResource.self)
}()

// Owned by one approval request (one registration for AWS). Only the parent/resource seal is reusable.
// Each caller must still verify the live process, CDHash and current policy.
package final class RequestSeals: Sendable {
    package init() {}
    @TaskLocal static var observeCall: (@Sendable (URL) -> Void)?

    private struct FileState: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private struct Seal: Equatable {
        let parentHash: Data
        let executable: FileState
        let main: FileState
        let resources: FileState
        let plist: FileState

        init?(_ code: SecStaticCode, bundle: URL, file: URL) {
            var raw: CFDictionary?
            guard SecCodeCopySigningInformation(code, [], &raw) == errSecSuccess,
                  let info = raw as? [CFString: Any], let hash = info[kSecCodeInfoUnique] as? Data,
                  let url = info[kSecCodeInfoMainExecutable] as? URL,
                  let executable = FileState(file), let main = FileState(url),
                  let resources = FileState(bundle.appendingPathComponent("Contents/_CodeSignature/CodeResources")),
                  let plist = FileState(bundle.appendingPathComponent("Contents/Info.plist")) else { return nil }
            parentHash = hash
            self.executable = executable
            self.main = main
            self.resources = resources
            self.plist = plist
        }
    }

    private struct Key: Hashable {
        let bundle: Data
        let resource: Data
    }

    private let results = Mutex<[Key: (seal: Seal, valid: Bool)]>([:])

    fileprivate func check(_ code: SecStaticCode, resource: URL, validate: () -> Bool) -> Bool {
        var path: CFURL?
        guard SecCodeCopyPath(code, [], &path) == errSecSuccess, let bundle = path as URL? else { return false }
        let key = Key(bundle: Data(bundle.path.utf8), resource: Data(resource.path.utf8))
        return results.withLock { results in
            guard let seal = Seal(code, bundle: bundle, file: resource) else { return false }
            if let previous = results[key] { return previous.valid && previous.seal == seal }
            let valid = validate() && Seal(code, bundle: bundle, file: resource) == seal
            results[key] = (seal, valid)
            return valid
        }
    }
}

func sealed(_ code: SecStaticCode, resource: URL, seals: RequestSeals? = nil) -> Bool {
    guard let validateSealedResource else { return false }
    func validate() -> Bool {
        RequestSeals.observeCall?(resource)
        return validateSealedResource(code, resource as CFURL, kSecCSStrictValidate, nil) == errSecSuccess
    }
    return seals?.check(code, resource: resource, validate: validate) ?? validate()
}

// Keep policy keys comparable across scans and live process captures. Security supplies
// the sealed Info.plist; a copied or renamed filename contributes no authority.
struct SignedLauncherIdentity {
    let designated: String
    let bundleID: String?
    let executable: String?

    init?(designated: String, information: [CFString: Any], isBundle: Bool) {
        self.designated = designated
        guard isBundle else {
            bundleID = nil
            executable = nil
            return
        }
        guard let plist = information[kSecCodeInfoPList] as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty,
              let name = plist["CFBundleExecutable"] as? String, !name.isEmpty,
              let main = information[kSecCodeInfoMainExecutable] as? URL,
              main.lastPathComponent == name else { return nil }
        bundleID = id
        executable = name
    }

    var key: String {
        guard let bundleID, let executable else { return designated }
        return Self.bundleKey(designated: designated, bundleID: bundleID, executable: executable)
    }

    static func developerIDKey(_ identifier: String, team: String, executable: String) -> String {
        let designated = #"identifier "\#(identifier)" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = \#(team)"#
        return bundleKey(designated: designated, bundleID: identifier, executable: executable)
    }

    static func bundleKey(designated: String, bundleID: String, executable: String) -> String {
        // Length prefixes keep arbitrary signed strings unambiguous.
        return "bundle[\(bundleID.utf8.count):\(bundleID)\(executable.utf8.count):\(executable)] \(designated)"
    }
}

public struct LauncherSettingsSnapshot: Codable, Sendable {
    public var settings: LauncherSettings
    public var known: [String: String]
    // Gate names for the same effective rules shown in execution control.
    public var gateNamesByLauncher: [String: Set<String>]?
    public func isListed(_ id: String) -> Bool {
        // A launcher saved directly in Verified Launchers has no initial assignment.
        if let prefs = settings.launchers[id], prefs.listedTools == nil || prefs.allowedIntermediaries?.isEmpty == false { return true }
        return !references(for: id).isEmpty
    }

    public func references(for id: String) -> [String] {
        let prefs = settings.launchers[id]
        var names: Set<String>
        if let gateNamesByLauncher {
            names = gateNamesByLauncher[id] ?? []
        } else {
            // Older helpers only identify explicit rules and saved enrollments.
            names = Set((prefs?.toolReferences ?? []).map { CredentialTool(rawValue: $0)?.title ?? $0 })
            if known[id] != nil && names.isEmpty { names.insert("Execution control") }
        }
        if let slot = prefs?.automaticSigningSlot { names.insert("GPG Signing (key \(slot))") }
        return names.sorted()
    }
    public var observedPaths: [String: String]?
    public var legacyLibraries: Set<String>?
    public var legacyDetached: Set<String>
    public var launcherNames: [String: String] {
        known.merging(settings.launchers.mapValues(\.name)) { _, saved in saved }
    }

    public func scriptRuntime(for id: String) -> LauncherRuntimeRequirement? {
        guard settings.launchers[id] != nil || known[id] != nil else { return nil }
        if settings.launchers[id]?.protectedToolPath != nil || id.hasPrefix(ProtectedLauncher.key(for: "/opt/bru/")) { return .protectedInstallation }
        let allowsLibraries = settings.launchers[id]?.allowLibraryValidationDisabled ?? (legacyLibraries?.contains(id) == true)
        return allowsLibraries ? .hardenedAllowingLibraryValidationDisabled : .hardened
    }

    public init(settings: LauncherSettings, known: [String: String], legacyDetached: Set<String>) {
        self.settings = settings; self.known = known; self.legacyDetached = legacyDetached
    }
}

public struct HelperSigner: Codable, Equatable, Sendable {
    public var identifier: String
    public var team: String?
    public var executableName: String? = nil
}

public struct SelectedLauncherHelper: Codable, Equatable, Sendable {
    public var name: String
    public var approvedException: LauncherRuntimeProtection?
    public var allowOutsideBundle: Bool?
    public var signer: HelperSigner?

    func admits(_ runtime: LauncherRuntimeProtection) -> Bool {
        runtime == .hardened || (runtime.requiresException && approvedException == runtime)
    }

    public init(name: String, signer: HelperSigner?) { self.name = name; self.signer = signer }
}

// The desktop download is a separately signed app, including when invoked from a shell.
package enum ClaudeCodeHelper {
    private static let identifier = "com.anthropic.claude-code"
    private static let team = "Q6L2SF6YDW"
    package static let key = SignedLauncherIdentity.developerIDKey(identifier, team: team, executable: "claude")
    package static let selection: SelectedLauncherHelper = {
        var helper = SelectedLauncherHelper(name: "Claude Code", signer: HelperSigner(identifier: identifier, team: team, executableName: "claude"))
        helper.allowOutsideBundle = true
        helper.approvedException = .hardenedWithLibraryValidationDisabled
        return helper
    }()
}

public struct LauncherPreferences: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var protectedToolPath: String?
    // Relative locations are transient scan results, or input from the legacy settings format.
    public var helpers: [String: String] = [:]
    public var scannedExceptions: [String: LauncherRuntimeProtection]?
    public var selectedHelpers: [String: SelectedLauncherHelper]?
    public var parentSigner: HelperSigner?
    public var helperSigners: [String: HelperSigner]?
    // Recorded only when upgrading an existing designated-requirement policy.
    public var previousRequirement: String?
    public var bundleIdentifier: String?
    public var initialPolicies: [String: LauncherRule]?
    public var listedTools: Set<String>?
    public var toolReferences: Set<String> { listedTools ?? [] }
    public var automaticSigningSlot: Int?
    package var allowedIntermediaries: Set<IntermediaryIdentity>?
    public var detached: Bool?
    public var isChatGPT: Bool {
        guard let signer = parentSigner else { return false }
        return ["com.openai.chat", "com.openai.codex"].contains(signer.identifier) && signer.team == "2DC432GLL2"
    }
    // Absent in settings that could grant library validation to the whole bundle.
    var usesIndividualHelperExceptions: Bool? = true
    public var allowLibraryValidationDisabled: Bool?
    public init(name: String, path: String) { self.name = name; self.path = path }

    mutating func migrateLibraryValidation(from scan: LauncherPreferences) {
        guard usesIndividualHelperExceptions != true, allowLibraryValidationDisabled == true else { return }
        for (path, key) in scan.helpers where scan.scannedExceptions?[path] == .hardenedWithLibraryValidationDisabled {
            if selectedHelpers?[key]?.approvedException == nil {
                selectedHelpers?[key]?.approvedException = .hardenedWithLibraryValidationDisabled
            }
        }
        usesIndividualHelperExceptions = true
    }

    // The picker uses paths to display the scan. Only identities leave the picker.
    public func forStorage() -> Self {
        guard parentSigner != nil || bundleIdentifier != nil else { return self }
        var saved = self
        saved.path = ""
        var selection = selectedHelpers ?? [:]
        for (location, key) in helpers {
            var helper = SelectedLauncherHelper(name: (location as NSString).lastPathComponent, signer: helperSigners?[location])
            helper.approvedException = selection[key]?.approvedException
            helper.allowOutsideBundle = selection[key]?.allowOutsideBundle
            selection[key] = helper
        }
        saved.scannedExceptions = nil
        saved.selectedHelpers = selection
        saved.helpers = [:]
        saved.helperSigners = nil
        return saved
    }
}

public struct LauncherSettings: Codable, Equatable, Sendable {
    public var revision: UUID?
    public var launchers: [String: LauncherPreferences] = [:]
    public static let store = VaultStore(service: "dev.mxcl.irnbru.verified-launchers")

    public static func load() throws -> Self {
        guard let data = try store.read("settings") else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    // The helper serializes settings writes on the main actor.
    @MainActor public static func loadUpgradingSelections() throws -> Self {
        var settings = try load()
        let original = settings
        try settings.upgradePathSelections()
        for (id, prefs) in settings.launchers where prefs.usesIndividualHelperExceptions != true &&
            prefs.allowLibraryValidationDisabled == true && prefs.selectedHelpers?.isEmpty == false {
            guard let bundle = prefs.bundleIdentifier,
                  let url = LauncherScan.installedApplication(bundleID: bundle, matching: id),
                  let scan = try? LauncherScan.scan(url), scan.requirement == id else { continue }
            settings.launchers[id]?.migrateLibraryValidation(from: scan.preferences)
        }
        if settings != original {
            settings.revision = UUID()
            try store.write(JSONEncoder().encode(settings), account: "settings")
        }
        return settings
    }

    mutating func upgradePathSelections() throws {
        for (id, old) in launchers where !old.path.isEmpty && !id.hasPrefix(ProtectedLauncher.key(for: "/opt/bru/")) {
            let saved = URL(fileURLWithPath: old.path)
            guard LauncherScan.identity(at: saved)?.identity.designated == id else { continue }
            let scan = try LauncherScan.scan(saved)
            guard scan.designatedRequirement == id else { continue }
            var prefs = old
            prefs.path = ""
            prefs.bundleIdentifier = scan.preferences.bundleIdentifier
            prefs.parentSigner = scan.preferences.parentSigner
            prefs.helpers = [:]
            prefs.helperSigners = [:]
            for (path, original) in old.helpers {
                let matches = scan.preferences.helpers.filter { location, key in
                    (location as NSString).lastPathComponent == (path as NSString).lastPathComponent &&
                    scan.designatedRequirements[key] == original
                }
                let identities = Set(matches.values)
                guard identities.count == 1, let match = matches.first else { continue }
                prefs.helpers[match.key] = match.value
                prefs.helperSigners?[match.key] = scan.preferences.helperSigners?[match.key]
            }
            if scan.requirement != id { prefs.previousRequirement = id }
            launchers.removeValue(forKey: id)
            if launchers[scan.requirement] == nil { launchers[scan.requirement] = prefs.forStorage() }
        }
    }

    public func upgradedKeys<Value>(_ original: [String: Value]) -> [String: Value] {
        var result = original
        for (id, prefs) in launchers {
            guard let old = prefs.previousRequirement, let value = result.removeValue(forKey: old) else { continue }
            if result[id] == nil { result[id] = value }
        }
        return result
    }

    public mutating func addReference(_ launcher: String, to gate: String) {
        guard var prefs = launchers[launcher], !prefs.toolReferences.contains(gate) else { return }
        prefs.listedTools = prefs.toolReferences.union([gate])
        launchers[launcher] = prefs
    }

    public mutating func captureEnrollmentPolicies(previous: Self, defaultRule: (String) throws -> LauncherRule) rethrows {
        for (id, prefs) in launchers {
            let old = previous.launchers[id]
            var policies = (old?.initialPolicies ?? [:]).filter { prefs.toolReferences.contains($0.key) }
            for gate in prefs.toolReferences.subtracting(old?.toolReferences ?? []) {
                policies[gate] = try defaultRule(gate)
            }
            launchers[id]?.initialPolicies = policies.isEmpty ? nil : policies
        }
    }

    public mutating func removeReference(_ launcher: String, from gate: String, hasOtherRule: Bool) {
        if var prefs = launchers[launcher] {
            prefs.listedTools = prefs.toolReferences.subtracting([gate])
            prefs.initialPolicies?.removeValue(forKey: gate)
            launchers[launcher] = prefs.toolReferences.isEmpty && prefs.automaticSigningSlot == nil && prefs.allowedIntermediaries?.isEmpty != false && !hasOtherRule ? nil : prefs
        }
        revision = UUID()
    }

    func parent(for execution: ProcessExecution, identity: SignedLauncherIdentity, signer: HelperSigner, liveHash: Data, runtime: LauncherRuntimeProtection, seals: RequestSeals? = nil, onFailure: (String) -> Void) throws -> VerifiedLauncher? {
        let helper = identity.key
        guard launchers.values.contains(where: { $0.selectedHelpers?[helper] != nil }) else { return nil }
        guard validateSealedResource != nil else {
            onFailure("The macOS API for verifying a single sealed launcher resource is unavailable.")
            return nil
        }
        let file = URL(fileURLWithPath: execution.path).resolvingSymlinksInPath()
        var enclosingParents = Set<String>()
        var app = file.deletingLastPathComponent()
        while app.path != "/" {
            defer { app.deleteLastPathComponent() }
            guard app.pathExtension == "app" else { continue }
            guard let parent = LauncherScan.identity(at: app, fast: true) else {
                if let id = Bundle(url: app)?.bundleIdentifier, launchers.values.contains(where: {
                    $0.bundleIdentifier == id && $0.selectedHelpers?[helper] != nil
                }) { onFailure("macOS could not verify the signing identity of " + app.lastPathComponent + ".") }
                continue
            }
            enclosingParents.insert(parent.requirement)
            guard let selected = launchers[parent.requirement], selected.selectedHelpers?[helper]?.admits(runtime) == true else { continue }
            guard sealed(parent.code, resource: file, seals: seals) else {
                onFailure("macOS could not verify that " + file.lastPathComponent + " is sealed by " + app.lastPathComponent + ".")
                continue
            }
            guard matchesLiveCodeHash(execution, file: file, expected: liveHash) else {
                onFailure("The running helper differs from the executable in " + app.lastPathComponent + ".")
                continue
            }
            try execution.validate()
            return VerifiedLauncher(execution: execution, identifier: parent.identifier, requirement: parent.requirement,
                                    runtime: runtime, name: app.deletingPathExtension().lastPathComponent, legacyRequirement: parent.identity.designated, endorsedHelperRequirement: helper, bundlePath: app.path)
        }
        var external: (String, URL, String, String)?
        for (parentID, prefs) in launchers where !enclosingParents.contains(parentID) {
            guard prefs.selectedHelpers?[helper]?.admits(runtime) == true,
                  prefs.selectedHelpers?[helper]?.allowOutsideBundle == true, prefs.selectedHelpers?[helper]?.signer == signer, let bundleID = prefs.bundleIdentifier else { continue }
            guard let located = LauncherScan.installedApplication(bundleID: bundleID, matching: parentID, fast: true) else {
                onFailure("macOS could not locate a verified copy of " + prefs.name + " for its selected helper.")
                continue
            }
            let parentURL = located.standardizedFileURL.resolvingSymlinksInPath()
            guard parentURL.pathExtension == "app", !file.path.hasPrefix(parentURL.path + "/"),
                  let parent = LauncherScan.identity(at: parentURL, fast: true), parent.requirement == parentID,
                  prefs.parentSigner == HelperSigner(identifier: parent.identifier, team: parent.team),
                  let main = Bundle(url: parentURL)?.executableURL, sealed(parent.code, resource: main, seals: seals) else {
                onFailure("macOS could not verify the executable sealed by " + parentURL.lastPathComponent + ".")
                continue
            }
            guard external == nil else { onFailure("Multiple enrolled apps claim this external helper."); return nil }
            external = (parentID, parentURL, parent.identifier, parent.identity.designated)
        }
        guard let (parentID, url, identifier, designated) = external else { return nil }
        if signer.team == nil {
            guard processSigningInformation(pid: execution.pid, requirement: try requirement("anchor apple"), mode: .launcher)?.matchesRequirement == true else { return nil }
        }
        guard matchesLiveCodeHash(execution, file: file, expected: liveHash) else {
            onFailure("The running external helper differs from its installed executable.")
            return nil
        }
        try execution.validate()
        return VerifiedLauncher(execution: execution, identifier: identifier, requirement: parentID, runtime: runtime,
                                name: url.deletingPathExtension().lastPathComponent, legacyRequirement: designated, endorsedHelperRequirement: helper, bundlePath: url.path)
    }
}

public struct LauncherScan: Sendable {
    public let requirement: String
    public let preferences: LauncherPreferences

    private(set) var designatedRequirement: String?
    private(set) var designatedRequirements: [String: String] = [:]

    @concurrent public static func inspect(_ selected: URL) async throws -> Self {
        try scan(selected)
    }

    public static func installedApplication(bundleID: String, matching key: String, fast: Bool = false) -> URL? {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).first {
            identity(at: $0, fast: fast)?.requirement == key
        }
    }

    fileprivate static func scan(_ selected: URL) throws -> Self {
        let url = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isApp = url.pathExtension == "app"
        guard isApp || ((try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                        && FileManager.default.isExecutableFile(atPath: url.path) && isLauncherHelperExecutable(at: url)) else {
            throw AuthorizationFailure("Choose a signed application or a native executable.")
        }
        let candidate = identity(at: url, nested: true)
        if let parent = candidate, let signer = ToolLauncher.signer(identifier: parent.identifier),
           SecStaticCodeCheckValidity(parent.code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),
                                      try IrnBruAuthorization.requirement(signer.requirement)) == errSecSuccess {
            var prefs = LauncherPreferences(name: signer.tool.rawValue, path: url.path)
            prefs.parentSigner = HelperSigner(identifier: parent.identifier, team: parent.team)
            return Self(requirement: signer.tool.key, preferences: prefs)
        }
        guard let parent = candidate, parent.runtime.allowsSecretGateAccess else {
            // Keep the existing exclusions and runtime requirements for vendor-signed code.
            var code: SecStaticCode?
            if !isApp, ProtectedLauncher.accepts(url),
               SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
               SecStaticCodeCheckValidity(code, [], try IrnBruAuthorization.requirement(launcherAnchor)) != errSecSuccess {
                let tool = ToolLauncher.bottle(at: url)
                var prefs = LauncherPreferences(name: tool?.rawValue ?? url.lastPathComponent, path: url.path)
                if tool != nil { prefs.protectedToolPath = url.path }
                return Self(requirement: tool?.key ?? ProtectedLauncher.key(for: url.path), preferences: prefs)
            }
            throw AuthorizationFailure("Choose an eligible signed launcher or a protected executable installed under /opt/bru.")
        }
        if !isApp, SecStaticCodeCheckValidity(parent.code, [], try IrnBruAuthorization.requirement("anchor apple")) == errSecSuccess {
            throw AuthorizationFailure("Choose the application bundle for an Apple platform launcher.")
        }
        var preferences = LauncherPreferences(name: url.deletingPathExtension().lastPathComponent, path: url.path)
        preferences.bundleIdentifier = parent.identity.bundleID
        var designated: [String: String] = [:]
        preferences.parentSigner = HelperSigner(identifier: parent.identifier, team: parent.team)
        if isApp, let files = FileManager.default.enumerator(at: url.appendingPathComponent("Contents"), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            let main = Bundle(url: url)?.executableURL?.resolvingSymlinksInPath()
            while let candidate = files.nextObject() as? URL {
                try Task.checkCancellation()
                guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      FileManager.default.isExecutableFile(atPath: candidate.path),
                      candidate.resolvingSymlinksInPath().path == candidate.path, candidate.path != main?.path,
                      isLauncherHelperExecutable(at: candidate), let helper = identity(at: candidate, nested: true),
                      sealed(parent.code, resource: candidate) else { continue }
                let path = String(candidate.path.dropFirst(url.path.count + 1))
                if helper.runtime.requiresException {
                    if preferences.scannedExceptions == nil { preferences.scannedExceptions = [:] }
                    preferences.scannedExceptions?[path] = helper.runtime
                }
                designated[helper.requirement] = helper.identity.designated
                preferences.helpers[path] = helper.requirement
                if preferences.helperSigners == nil { preferences.helperSigners = [:] }
                preferences.helperSigners?[path] = HelperSigner(identifier: helper.identifier, team: helper.team, executableName: helper.identity.executable)
            }
        }
        return Self(requirement: parent.requirement, preferences: preferences, designatedRequirement: parent.identity.designated, designatedRequirements: designated)
    }

    static func mainSealFailure(bundle: URL, executable: URL, liveHash: Data, execution: ProcessExecution, seals: RequestSeals? = nil) -> String? {
        guard validateSealedResource != nil else {
            return "The macOS API for verifying a single sealed launcher resource is unavailable."
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              sealed(code, resource: executable, seals: seals) else {
            return "macOS could not verify that " + executable.lastPathComponent + " is sealed by " + bundle.lastPathComponent + "."
        }
        guard matchesLiveCodeHash(execution, file: executable, expected: liveHash) else {
            return "The running launcher differs from the executable in " + bundle.lastPathComponent + "."
        }
        return nil
    }

    fileprivate static func identity(at url: URL, nested: Bool = false, fast: Bool = false) -> (code: SecStaticCode, identifier: String, requirement: String, team: String?, identity: SignedLauncherIdentity, runtime: LauncherRuntimeProtection)? {
        var code: SecStaticCode?
        var raw: CFDictionary?
        var text: CFString?
        let flags = SecCSFlags(rawValue: fast ? kSecCSBasicValidateOnly : kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSDoNotValidateResources)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              let anchor = try? IrnBruAuthorization.requirement(launcherAnchor),
              SecStaticCodeCheckValidity(code, flags, anchor) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation), &raw) == errSecSuccess,
              let info = raw as? [CFString: Any], nested || launcherRuntimeProtection(signingInformation: info).allowsSecretGateAccess,
              let id = info[kSecCodeInfoIdentifier] as? String, !excludedLauncherIdentifiers.contains(id),
              let dr = info[kSecCodeInfoDesignatedRequirement],
              SecStaticCodeCheckValidity(code, flags, (dr as! SecRequirement)) == errSecSuccess,
              SecRequirementCopyString(dr as! SecRequirement, [], &text) == errSecSuccess, let text else { return nil }
        var codeURL: CFURL?
        guard SecCodeCopyPath(code, [], &codeURL) == errSecSuccess, let location = codeURL as URL?,
              let identity = SignedLauncherIdentity(designated: text as String, information: info, isBundle: location.hasDirectoryPath)
        else { return nil }
        return (code, id, identity.key, info[kSecCodeInfoTeamIdentifier] as? String, identity, launcherRuntimeProtection(signingInformation: info))
    }
}

// Execute permission also appears on dylibs and loadable bundles. Only MH_EXECUTE
// images can independently launch and represent a Launcher.
func isLauncherHelperExecutable(at url: URL) -> Bool {
    guard let file = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? file.close() }
    func read(at offset: UInt64, count: Int) -> [UInt8] {
        guard (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.read(upToCount: count), data.count == count else { return [] }
        return Array(data)
    }
    func integer(_ bytes: ArraySlice<UInt8>, littleEndian: Bool) -> UInt64 {
        (littleEndian ? Array(bytes.reversed()) : Array(bytes)).reduce(0) { ($0 << 8) | UInt64($1) }
    }
    func isExecutableHeader(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        let magic = integer(bytes[0..<4], littleEndian: false)
        guard [0xfeedface, 0xfeedfacf, 0xcefaedfe, 0xcffaedfe].contains(magic) else { return false }
        return integer(bytes[12..<16], littleEndian: magic == 0xcefaedfe || magic == 0xcffaedfe) == UInt64(MH_EXECUTE)
    }
    let header = read(at: 0, count: 16)
    if isExecutableHeader(header) { return true }
    guard header.count == 16 else { return false }
    let magic = integer(header[0..<4], littleEndian: false)
    guard [0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca].contains(magic) else { return false }
    let littleEndian = magic == 0xbebafeca || magic == 0xbfbafeca
    let is64 = magic == 0xcafebabf || magic == 0xbfbafeca
    let count = integer(header[4..<8], littleEndian: littleEndian)
    // Bound work on untrusted universal headers; signatures are verified separately.
    guard count > 0, count <= 64 else { return false }
    let stride = is64 ? 32 : 20
    let table = read(at: 8, count: Int(count) * stride)
    guard table.count == Int(count) * stride else { return false }
    for index in 0..<Int(count) {
        let start = index * stride + 8
        let offset = integer(table[start..<(start + (is64 ? 8 : 4))], littleEndian: littleEndian)
        guard offset >= UInt64(8 + table.count),
              isExecutableHeader(read(at: offset, count: 16)) else { return false }
    }
    return true
}


package enum IntermediaryIdentity: Codable, Hashable, Sendable {
    case signed(requirement: String, identifier: String, runtime: LauncherRuntimeRequirement)
    case protectedPath(String)

    package var label: String {
        switch self {
        case let .signed(_, identifier, runtime):
            return "Signed · " + identifier + (runtime == .hardenedAllowingLibraryValidationDisabled ? " · Library validation disabled" : "")
        case let .protectedPath(path): return "Root-protected · " + path
        }
    }

    package var key: String {
        switch self {
        case let .signed(requirement, _, runtime): return runtime.rawValue + ":" + requirement
        case let .protectedPath(path): return ProtectedLauncher.key(for: path)
        }
    }

    // String equality alone folds distinct Unicode encodings of paths.
    func matches(_ other: Self) -> Bool { self == other && key.utf8.elementsEqual(other.key.utf8) }
}

package struct LauncherIntermediary: Equatable, Sendable {
    package let path: String // Current request display only.
    package let identity: IntermediaryIdentity
    package let launcher: VerifiedLauncher
    package var appleSigned = false
    var additionalIdentities: [VerifiedLauncher] = []

    func isAllowed(in settings: LauncherSettings) -> Bool {
        settings.launchers[launcher.requirement]?.allowedIntermediaries?.contains(where: identity.matches) == true
    }

    func adding(to current: LauncherSettings) -> LauncherSettings {
        var next = current
        var prefs = current.launchers[launcher.requirement] ?? LauncherPreferences(name: launcher.name, path: "")
        prefs.allowedIntermediaries = (prefs.allowedIntermediaries ?? []).union([identity])
        next.launchers[launcher.requirement] = prefs
        next.revision = UUID()
        return next
    }

    @MainActor package func save(in reviewed: LauncherSettings) throws -> LauncherSettings {
        guard try LauncherSettings.load() == reviewed else { throw AuthorizationFailure("Launcher settings changed.") }
        let saved = adding(to: reviewed)
        try LauncherSettings.store.write(JSONEncoder().encode(saved), account: "settings")
        return saved
    }
}

extension LauncherSettings {
    // Compare the same sealed identities used for live authorization. Display names
    // and signer metadata supplied by the settings UI are not proof of identity.
    private static let terminalKeys: Set<String> = [
        SignedLauncherIdentity.bundleKey(designated: #"identifier "com.apple.Terminal" and anchor apple"#,
                                         bundleID: "com.apple.Terminal", executable: "Terminal"),
        SignedLauncherIdentity.developerIDKey("com.superlogical.rex", team: "AG92C3PT77", executable: "Rex"),
        SignedLauncherIdentity.bundleKey(
            designated: #"anchor apple generic and identifier "com.googlecode.iterm2" and (certificate leaf[field.1.2.840.113635.100.6.1.9] /* exists */ or certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = H7V7XYVQ7D)"#,
            bundleID: "com.googlecode.iterm2", executable: "iTerm2"),
        SignedLauncherIdentity.bundleKey(
            designated: #"identifier "com.mitchellh.ghostty" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = "24VZTF6M5V""#,
            bundleID: "com.mitchellh.ghostty", executable: "ghostty"),
    ]

    package static func defaultIntermediaries(for id: String) -> Set<IntermediaryIdentity>? {
        let prefix = ProtectedLauncher.key(for: "")
        guard terminalKeys.contains(id) || (id.hasPrefix(prefix) &&
            ProtectedLauncher.isInstalledTool(String(id.dropFirst(prefix.count)), formula: "herdr", executable: "herdr"))
        else { return nil }
        return [.signed(requirement: #"identifier "com.apple.zsh" and anchor apple"#,
                        identifier: "com.apple.zsh", runtime: .hardened)]
    }

    // Once enrolled, only a reviewed live chain can add or restore a rule.
    package func validateIntermediaryEdit(from previous: Self) throws {
        for (id, prefs) in launchers {
            guard let requested = prefs.allowedIntermediaries, !requested.isEmpty else { continue }
            let old: Set<IntermediaryIdentity>
            if let saved = previous.launchers[id] {
                old = saved.allowedIntermediaries ?? []
            } else {
                old = Self.defaultIntermediaries(for: id) ?? []
            }
            for identity in requested where !old.contains(where: identity.matches) {
                throw AuthorizationFailure("Approve a new intermediary in the live request.")
            }
        }
    }
}
