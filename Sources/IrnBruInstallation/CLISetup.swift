import Foundation
import Darwin
import Security

extension InstallationStore {
    public func installBundledCLI() throws {
        let source = URL(fileURLWithPath: "/Applications/IrnBru.app/Contents/MacOS/bru")
        try linkCLI(source: source) { url in
            var code: SecStaticCode?, requirement: SecRequirement?
            let rule = "identifier \"dev.mxcl.irnbru.bru\" and anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
                throw InstallError.message("The bundled bru command could not be verified. Reinstall IrnBru.")
            }
        }
    }
    func linkCLI(source: URL, verify: (URL) throws -> Void) throws {
        try locked {
            try verify(source)
            let bin = try directory("bin", at: root); defer { close(bin) }
            if let target = try publicLink("bin/bru") {
                if target == source.path { return }
                let parts = target.components(separatedBy: "/")
                let legacy = (parts.count == 5 && parts.prefix(3).elementsEqual(["..", "pkg", "bru"]) && Catalog.validDigest(parts[3]) && parts[4] == "bru")
                    || (parts.count == 4 && parts.prefix(2).elementsEqual(["..", "cli"]) && Catalog.validDigest(parts[2]) && parts[3] == "bru")
                guard legacy else { throw InstallError.message("Cannot install bru: /opt/bru/bin/bru points to an unrelated command.") }
            }
            let temporary = ".bru-" + UUID().uuidString
            defer { unlinkat(bin, temporary, 0) }
            // shortcut: moving the app breaks this link; add discovery if app relocation is supported.
            guard symlinkat(source.path, bin, temporary) == 0,
                  renameat(bin, temporary, bin, "bru") == 0, fsync(bin) == 0 else { throw Self.failure() }
        }
    }
}
