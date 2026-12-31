import AppKit
import Foundation
import Security

// The installed executable has no input, output path, key or message options.
// Its only output is an encapsulated, verified IrnBru catalog on stdout.
struct SignerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum CatalogLauncher {
    // The app can launch the signer through Codex helpers, a shell and Python.
    // Only the main app qualifies. Never trust a process name or caller-supplied PID.
    private static func chatGPTAncestor() -> AVProcessIdentity? {
        var child = AVProcessIdentity()
        guard av_process_identity(getpid(), &child), child.pidversion > 0 else { return nil }
        for _ in 0..<32 {
            var parent = AVProcessIdentity()
            guard av_original_parent_identity(&child, &parent) else { return nil }
            let matches = withUnsafeBytes(of: parent.path) {
                $0.starts(with: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\0".utf8)
            }
            if matches { return parent }
            child = parent
        }
        return nil
    }

    static func verifiedChatGPT() -> Bool {
        let rule = #"anchor apple generic and (identifier "com.openai.codex" or identifier "com.openai.chat") and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "2DC432GLL2""#
        var requirement: SecRequirement?
        var code: SecCode?
        guard let before = chatGPTAncestor(),
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: NSNumber(value: before.pid)] as CFDictionary,
                                             [], &code) == errSecSuccess, let code,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              // Repeat the original-parent walk to bind the signature to the same live execution.
              let after = chatGPTAncestor() else { return false }
        return before.pid == after.pid && before.pidversion == after.pidversion && before.start_usec == after.start_usec
    }
}

struct CatalogCandidate {
    typealias Object = [String: Any]
    let fields: Object
    let pins: [String: Object]
    let vendors: [String: Object]

    init(_ data: Data) throws {
        guard data.count <= ReviewedCatalog.limit,
              let fields = try JSONSerialization.jsonObject(with: data) as? Object,
              Set(fields.keys).subtracting(["caCertificates"]) == ["pins", "fontconfig", "vendors", "awsManifestDeflate"],
              let pins = fields["pins"] as? [String: Object],
              let fontconfig = fields["fontconfig"] as? Object,
              let vendors = fields["vendors"] as? [String: Object], Set(vendors.keys) == ["aws", "mise", "uv"],
              let encoded = fields["awsManifestDeflate"] as? String, let manifest = Data(base64Encoded: encoded),
              !manifest.isEmpty, pins["fontconfig"] != nil, pins["ca-certificates"] != nil
        else { throw SignerError("Invalid catalog fields.") }
        for (name, pin) in pins { try Self.validate(name, pin) }
        try Self.validate("fontconfig", fontconfig)
        if let ca = fields["caCertificates"] {
            guard let pin = ca as? Object else { throw SignerError("Invalid CA replacement.") }
            try Self.validate("ca-certificates", pin)
        }
        guard Self.digest(vendors["aws"]?["manifestDigest"]) else { throw SignerError("Invalid AWS manifest digest.") }
        for (name, vendor) in vendors {
            if name != "aws" {
                guard let files = vendor["files"] as? [String: String], !files.isEmpty,
                      files.values.allSatisfy({ Self.digest($0) }) else {
                    throw SignerError("Invalid file digests for \(name).")
                }
            }
            guard let version = vendor["version"] as? String,
                  version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil,
                  Self.digest(vendor[name == "aws" ? "packageDigest" : "archive"]) else {
                throw SignerError("Invalid vendor release for \(name).")
            }
        }
        self.fields = fields
        self.pins = pins
        self.vendors = vendors
    }

    private static func digest(_ value: Any?) -> Bool {
        (value as? String)?.wholeMatch(of: /[0-9a-f]{64}/) != nil
    }

    private static func validate(_ name: String, _ pin: Object) throws {
        let repo = name.replacingOccurrences(of: "@", with: "/").replacingOccurrences(of: "+", with: "x")
        let shard = name.hasPrefix("lib") ? "lib" : String(name.prefix(1))
        guard name.wholeMatch(of: /[a-z0-9][a-z0-9+@._-]*/) != nil,
              pin["name"] as? String == name, pin["tap"] as? String == "homebrew/core",
              pin["disabled"] as? Bool == false,
              pin["ruby_source_path"] as? String == "Formula/\(shard)/\(name).rb",
              let versions = pin["versions"] as? Object, let version = versions["stable"] as? String,
              !version.isEmpty, pin["dependencies"] is [String],
              let head = pin["tap_git_head"] as? String, head.wholeMatch(of: /[a-f0-9]{40}/) != nil,
              digest((pin["ruby_source_checksum"] as? Object)?["sha256"]),
              let stable = (pin["bottle"] as? Object)?["stable"] as? Object,
              let files = stable["files"] as? [String: Object], files.count == 1,
              let (tag, file) = files.first, tag == "all" || tag == "arm64_golden_gate",
              let sha = file["sha256"] as? String, digest(sha),
              file["url"] as? String == "https://ghcr.io/v2/homebrew/core/\(repo)/blobs/sha256:\(sha)"
        else { throw SignerError("Invalid reviewed Homebrew pin or bottle for \(name).") }
    }

    func payload(issued: Int) throws -> Data {
        var body = fields
        body["format"] = "dev.mxcl.irnbru.core-pins.v1"
        body["issued"] = issued
        body["expires"] = issued + 30 * 86400
        let data = try Self.json(body)
        guard data.count <= ReviewedCatalog.limit else { throw SignerError("Catalog too large.") }
        return data
    }

    private static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    func reviewText(previous cms: Data, now: Date, verifiedChatGPT: Bool = false) throws -> String? {
        let previous: ReviewedCatalog
        do {
            previous = try ReviewedCatalog(cms, now: now)
        } catch ReviewedCatalog.Failure.expired {
            return "The previous catalog is outside its validity period. Review all sources before signing."
        }
        if verifiedChatGPT { return nil }
        if try payload(issued: previous.issued) == Self.json(JSONSerialization.jsonObject(with: previous.payload)) {
            return Double(previous.expires) - now.timeIntervalSince1970 <= 7 * 86400
                ? nil : "No catalog changes. Renew the signature early?"
        }
        guard let before = try JSONSerialization.jsonObject(with: previous.payload) as? Object else {
            throw SignerError("Invalid previous catalog.")
        }
        var changes: [String] = []
        for group in ["pins", "vendors"] {
            let old = before[group] as? [String: Object] ?? [:]
            let new = group == "pins" ? pins : vendors
            for name in Set(old.keys).union(new.keys).sorted() {
                if old[name] == nil { changes.append("Added \(name)") }
                else if new[name] == nil { changes.append("Removed \(name)") }
                else if let was = old[name], let next = new[name], try Self.json(was) != Self.json(next) {
                    let keys = try Set(was.keys).union(next.keys).filter { key in
                        try Self.json([was[key] ?? NSNull()]) != Self.json([next[key] ?? NSNull()])
                    }.sorted()
                    changes.append("Updated \(name) (\(keys.joined(separator: ", ")))")
                }
            }
        }
        for key in ["caCertificates", "fontconfig"] {
            if try Self.json(before[key] ?? Object()) != Self.json(fields[key] ?? Object()) {
                changes.append("Updated \(key) replacement")
            }
        }
        if before["awsManifestDeflate"] as? String != fields["awsManifestDeflate"] as? String {
            changes.append("Updated AWS manifest")
        }
        return changes.isEmpty ? "Catalog metadata changed. Review the source files." : changes.joined(separator: "\n")
    }
}

#if !TESTING
@main struct CatalogSigner {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            guard args.isEmpty || args == ["--validate"] else { throw SignerError("Unsupported signer arguments.") }
            guard URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path == root.path else {
                throw SignerError("Wrong checkout. This signer was built for \(root.path).")
            }
            let candidate = try loadCandidate()
            if !args.isEmpty {
                print("Validated \(candidate.pins.count) Homebrew pins and vendor releases without signing.")
                print("Verified ChatGPT ancestor: \(CatalogLauncher.verifiedChatGPT())")
                return
            }
            let path = root.appendingPathComponent("Native/bru/preparation/core-post-install/pins.cms")
            guard path.resolvingSymlinksInPath() == path else { throw SignerError("Unexpected catalog path.") }
            let previous = try Data(contentsOf: path)
            let now = Date()
            let body = try candidate.payload(issued: Int(now.timeIntervalSince1970))
            try review(candidate, previous, now)
            let cms = try sign(body)
            let verified = try ReviewedCatalog(cms)
            guard verified.payload == body else { throw SignerError("Signed bytes differ from the reviewed catalog.") }
            try FileHandle.standardOutput.write(contentsOf: cms)
        } catch {
            FileHandle.standardError.write(Data("Catalog signer: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    // Freeze the same bottle and manifest checks used by --check into the code
    // signature. The isolated interpreter has no checkout imports or inherited settings.
    static func loadCandidate() throws -> CatalogCandidate {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-S", "-c", inputChecks, root.path]
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let reader = output.fileHandleForReading
        var data = Data()
        while data.count <= ReviewedCatalog.limit, let chunk = try reader.read(upToCount: 65536), !chunk.isEmpty {
            data.append(chunk)
        }
        try reader.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SignerError("Catalog preparation failed.") }
        return try CatalogCandidate(data)
    }

    @MainActor static func review(_ candidate: CatalogCandidate, _ cms: Data, _ now: Date) throws {
        guard let description = try candidate.reviewText(previous: cms, now: now,
                                                         verifiedChatGPT: CatalogLauncher.verifiedChatGPT()) else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate()
        let alert = NSAlert()
        alert.messageText = "Sign \(candidate.pins.count) Homebrew pins and 3 vendor releases for 30 days?"
        alert.informativeText = root.path
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.string = description
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Sign Catalog")
        guard alert.runModal() == .alertSecondButtonReturn else { throw SignerError("Signing cancelled.") }
    }

    static func check(_ status: OSStatus) throws {
        if status != errSecSuccess {
            throw SignerError((SecCopyErrorMessageString(status, nil) as String?) ?? "Security error \(status)")
        }
    }

    // Use only the identity that signed this installed Developer ID executable.
    static func identity() throws -> SecIdentity {
        var code: SecCode?
        var requirement: SecRequirement?
        var info: CFDictionary?
        let rule = #"anchor apple generic and identifier "dev.mxcl.irnbru.catalog-signer" and certificate leaf[subject.OU] = "ZU76A67LGU" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        try check(SecRequirementCreateWithString(rule as CFString, [], &requirement))
        try check(SecCodeCopySelf([], &code))
        guard let code, let requirement else { throw SignerError("Missing signing requirement.") }
        try check(SecCodeCheckValidity(code, [], requirement))
        var diskCode: SecStaticCode?
        try check(SecCodeCopyStaticCode(code, [], &diskCode))
        guard let diskCode else { throw SignerError("Missing signer executable.") }
        try check(SecCodeCopySigningInformation(diskCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info))
        guard let certificates = (info as NSDictionary?)?[kSecCodeInfoCertificates] as? [SecCertificate],
              let leaf = certificates.first else { throw SignerError("Missing signer certificate.") }
        var identity: SecIdentity?
        try check(SecIdentityCreateWithCertificate(nil, leaf, &identity))
        guard let identity else { throw SignerError("Missing Developer ID private key.") }
        return identity
    }

    private static func sign(_ body: Data) throws -> Data {
        let signer = try identity()
        var encoder: CMSEncoder?
        try check(CMSEncoderCreate(&encoder))
        guard let encoder else { throw SignerError("Cannot create CMS encoder.") }
        try check(CMSEncoderSetSignerAlgorithm(encoder, kCMSEncoderDigestAlgorithmSHA256))
        try check(CMSEncoderAddSigners(encoder, signer))
        try body.withUnsafeBytes { try check(CMSEncoderUpdateContent(encoder, $0.baseAddress!, $0.count)) }
        var result: CFData?
        try check(CMSEncoderCopyEncodedContent(encoder, &result))
        guard let result else { throw SignerError("No signed catalog produced.") }
        return result as Data
    }
}
#endif
