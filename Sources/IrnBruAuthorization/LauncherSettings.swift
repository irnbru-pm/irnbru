import Darwin
import Foundation
import Security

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

// The resource must be sealed by this particular parent, including at each policy checkpoint.
private func sealed(_ code: SecStaticCode, resource: URL) -> Bool {
    validateSealedResource?(code, resource as CFURL, kSecCSStrictValidate, nil) == errSecSuccess
}

public struct LauncherSettingsSnapshot: Codable, Sendable {
    public var settings: LauncherSettings
    public var known: [String: String]
    public var observedPaths: [String: String]?
    public var legacyLibraries: Set<String>?
    public var legacyDetached: Set<String>
    public var launcherNames: [String: String] {
        known.merging(settings.launchers.mapValues(\.name)) { _, saved in saved }
    }

    public func scriptRuntimes(for id: String) -> [LauncherRuntimeRequirement] {
        guard settings.launchers[id] != nil || known[id] != nil else { return [] }
        if id.hasPrefix(ProtectedLauncher.key(for: "/opt/bru/")) { return [.protectedInstallation] }
        let allowsLibraries = settings.launchers[id]?.allowLibraryValidationDisabled ?? (legacyLibraries?.contains(id) == true)
        return allowsLibraries ? [.hardened, .hardenedAllowingLibraryValidationDisabled] : [.hardened]
    }

    public init(settings: LauncherSettings, known: [String: String], legacyDetached: Set<String>) {
        self.settings = settings; self.known = known; self.legacyDetached = legacyDetached
    }
}

public struct HelperSigner: Codable, Equatable, Sendable {
    public var identifier: String
    public var team: String?
}

public struct LauncherPreferences: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var helpers: [String: String] = [:] // Bundle-relative executable path to designated requirement.
    public var parentSigner: HelperSigner?
    public var helperSigners: [String: HelperSigner]?
    public var allowOutsideBundle: Bool?
    // Manually added launchers are listed in GitHub CLI until another gate references them.
    public var initialPolicies: [String: LauncherRule]?
    public var listedTools: Set<String>?
    public var toolReferences: Set<String> { listedTools ?? ["gh"] }
    public var automaticSigningSlot: Int?
    public var detached: Bool?
    public var allowLibraryValidationDisabled: Bool?
    public init(name: String, path: String) { self.name = name; self.path = path }
}

public struct LauncherSettings: Codable, Equatable, Sendable {
    public var revision: UUID?
    public var launchers: [String: LauncherPreferences] = [:]
    public static let store = VaultStore(service: "dev.mxcl.irnbru.verified-launchers")

    public static func load() throws -> Self {
        guard let data = try store.read("settings") else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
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
            launchers[launcher] = prefs.toolReferences.isEmpty && prefs.automaticSigningSlot == nil && !hasOtherRule ? nil : prefs
        }
        revision = UUID()
    }

    func parent(for execution: ProcessExecution, helper: String, signer: HelperSigner, liveHash: Data, runtime: LauncherRuntimeProtection) throws -> VerifiedLauncher? {
        guard launchers.values.contains(where: { $0.helpers.values.contains(helper) }) else { return nil }
        let file = URL(fileURLWithPath: execution.path).resolvingSymlinksInPath()
        var app = file.deletingLastPathComponent()
        while app.path != "/" {
            defer { app.deleteLastPathComponent() }
            guard app.pathExtension == "app" else { continue }
            let relative = String(file.path.dropFirst(app.path.count + 1))
            guard launchers.values.contains(where: { $0.helpers[relative] == helper }),
                  let parent = LauncherScan.identity(at: app),
                  let selected = launchers[parent.requirement], selected.helpers[relative] == helper,
                  sealed(parent.code, resource: file),
                  liveProcessSigningInformation(pid: execution.pid, requirement: try requirement(helper))?.matchesRequirement == true,
                  liveExecutableCodeIdentity(pid: execution.pid, executableURL: file) == liveHash else { continue }
            try execution.validate()
            return VerifiedLauncher(execution: execution, identifier: parent.identifier, requirement: parent.requirement,
                                    runtime: runtime, name: app.deletingPathExtension().lastPathComponent, endorsedHelperRequirement: helper, bundlePath: app.path)
        }
        var external: (String, URL, String)?
        for (parentID, prefs) in launchers where prefs.allowOutsideBundle == true {
            guard !prefs.path.isEmpty, prefs.helpers.contains(where: {
                $0.value == helper && prefs.helperSigners?[$0.key] == signer
            }) else { continue }
            let parentURL = URL(fileURLWithPath: prefs.path).standardizedFileURL.resolvingSymlinksInPath()
            guard parentURL.pathExtension == "app", !file.path.hasPrefix(parentURL.path + "/"),
                  let parent = LauncherScan.identity(at: parentURL), parent.requirement == parentID,
                  prefs.parentSigner == HelperSigner(identifier: parent.identifier, team: parent.team),
                  SecStaticCodeCheckValidity(parent.code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),
                                             try requirement(parentID)) == errSecSuccess else { continue }
            guard external == nil else { return nil }
            external = (parentID, parentURL, parent.identifier)
        }
        guard let (parentID, url, identifier) = external else { return nil }
        if signer.team == nil {
            guard liveProcessSigningInformation(pid: execution.pid, requirement: try requirement("anchor apple"))?.matchesRequirement == true else { return nil }
        }
        guard liveProcessSigningInformation(pid: execution.pid, requirement: try requirement(helper))?.matchesRequirement == true,
              liveExecutableCodeIdentity(pid: execution.pid, executableURL: file) == liveHash else { return nil }
        try execution.validate()
        return VerifiedLauncher(execution: execution, identifier: identifier, requirement: parentID, runtime: runtime,
                                name: url.deletingPathExtension().lastPathComponent, endorsedHelperRequirement: helper, bundlePath: url.path)
    }
}

public struct LauncherScan: Sendable {
    public let requirement: String
    public let preferences: LauncherPreferences

    @concurrent public static func inspect(_ selected: URL) async throws -> Self {
        let url = selected.standardizedFileURL.resolvingSymlinksInPath()
        let isApp = url.pathExtension == "app"
        guard isApp || ((try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                        && FileManager.default.isExecutableFile(atPath: url.path) && isLauncherHelperExecutable(at: url)) else {
            throw AuthorizationFailure("Choose a signed application or a native executable.")
        }
        guard let parent = identity(at: url) else {
            // Keep the existing exclusions and runtime requirements for vendor-signed code.
            var code: SecStaticCode?
            if !isApp, ProtectedLauncher.accepts(url),
               SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
               SecStaticCodeCheckValidity(code, [], try IrnBruAuthorization.requirement(launcherAnchor)) != errSecSuccess {
                return Self(requirement: ProtectedLauncher.key(for: url.path),
                            preferences: LauncherPreferences(name: url.lastPathComponent, path: url.path))
            }
            throw AuthorizationFailure("Choose an eligible signed launcher or a protected executable installed under /opt/bru.")
        }
        if !isApp, SecStaticCodeCheckValidity(parent.code, [], try IrnBruAuthorization.requirement("anchor apple")) == errSecSuccess {
            throw AuthorizationFailure("Choose the application bundle for an Apple platform launcher.")
        }
        var preferences = LauncherPreferences(name: url.deletingPathExtension().lastPathComponent, path: url.path)
        preferences.parentSigner = HelperSigner(identifier: parent.identifier, team: parent.team)
        if isApp, let files = FileManager.default.enumerator(at: url.appendingPathComponent("Contents"), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            let main = Bundle(url: url)?.executableURL?.resolvingSymlinksInPath()
            while let candidate = files.nextObject() as? URL {
                try Task.checkCancellation()
                guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      FileManager.default.isExecutableFile(atPath: candidate.path),
                      candidate.resolvingSymlinksInPath().path == candidate.path, candidate.path != main?.path,
                      isLauncherHelperExecutable(at: candidate), let helper = identity(at: candidate),
                      sealed(parent.code, resource: candidate) else { continue }
                let path = String(candidate.path.dropFirst(url.path.count + 1))
                preferences.helpers[path] = helper.requirement
                if preferences.helperSigners == nil { preferences.helperSigners = [:] }
                preferences.helperSigners?[path] = HelperSigner(identifier: helper.identifier, team: helper.team)
            }
        }
        return Self(requirement: parent.requirement, preferences: preferences)
    }

    fileprivate static func identity(at url: URL) -> (code: SecStaticCode, identifier: String, requirement: String, team: String?)? {
        var code: SecStaticCode?
        var raw: CFDictionary?
        var text: CFString?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSDoNotValidateResources)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              let anchor = try? IrnBruAuthorization.requirement(launcherAnchor),
              SecStaticCodeCheckValidity(code, flags, anchor) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation), &raw) == errSecSuccess,
              let info = raw as? [CFString: Any], launcherRuntimeProtection(signingInformation: info).allowsSecretGateAccess,
              let id = info[kSecCodeInfoIdentifier] as? String, !excludedLauncherIdentifiers.contains(id),
              let dr = info[kSecCodeInfoDesignatedRequirement],
              SecStaticCodeCheckValidity(code, flags, (dr as! SecRequirement)) == errSecSuccess,
              SecRequirementCopyString(dr as! SecRequirement, [], &text) == errSecSuccess, let text else { return nil }
        return (code, id, text as String, info[kSecCodeInfoTeamIdentifier] as? String)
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

