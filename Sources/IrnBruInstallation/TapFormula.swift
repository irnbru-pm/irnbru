import Foundation

struct TapFormula: Hashable {
    let rawValue: String
    private init(_ name: String) { rawValue = name }

    static let terraform = Self("terraform"), packer = Self("packer"), terraformLS = Self("terraform-ls")
    static let awsSelector = Self("ec2-instance-selector"), awsRunner = Self("codecatalyst-runner-cli")
    static let tart = Self("tart"), orchard = Self("orchard"), softnet = Self("softnet")
    static let tunnelClient = Self("tunnel-client"), tartGuest = Self("tart-guest-agent")
    static let mongoTools = Self("mongodb-database-tools")
    static let allCases: [Self] = [
        .terraform, .packer, .terraformLS, .awsSelector, .awsRunner, .tart, .orchard,
        .softnet, .tunnelClient, .tartGuest, .mongoTools,
    ] + archives.keys.sorted().map(Self.init)

    private struct Archive: Decodable {
        struct Member: Decodable { let to, digest: String; let executable: Bool }
        let qualified, revision, version, url, sha256: String
        let dependencies, conflicts: [String]
        struct Generated: Decodable { let digest: String }
        let generated: [String: Generated]?
        let output_digests: [String: String]?
        let links: [String: String]?
        let files: [Member]
        struct Operation: Decodable { let to: String; let wrapper: String? }
        let operations: [Operation]
    }
    private static let archives = try! JSONDecoder().decode([String: Archive].self, from: Data(PackageResources.PopularArchives_json))
    private var archive: Archive? { Self.archives[rawValue] }
    var tap: String {
        if let archive { return archive.qualified.split(separator: "/").dropLast().joined(separator: "/") }
        return switch self {
        case .awsRunner, .awsSelector: "aws/tap"
        case .tartGuest, .tart, .orchard, .tunnelClient, .softnet: "openai/tools"
        case .mongoTools: "mongodb/brew"
        default: "hashicorp/tap"
        }
    }
    var storeName: String { "tap." + tap.split(separator: "/")[0] + "." + rawValue }
    var executables: Set<String> {
        if let archive {
            return Set(files(version: archive.version).filter { $0.hasPrefix("bin/") }.map { String($0.dropFirst(4)) })
        }
        return switch self {
        case .awsRunner: ["ccr"]
        case .mongoTools: ["bsondump", "mongodump", "mongoexport", "mongofiles",
                           "mongoimport", "mongorestore", "mongostat", "mongotop"]
        default: [rawValue]
        }
    }
    var dependencies: [String] {
        guard let archive else { return self == .tart ? [Self.softnet.storeName] : [] }
        return archive.dependencies.map { name in
            Self.allCases.first { $0.tap + "/" + $0.rawValue == name }?.storeName ?? name
        }
    }
    private struct CompletionPin: Decodable {
        struct PrivateFile: Decodable { let name: String; let executable: Bool }
        let bun_install: Bool?
        let direct_shells: [String]?
        let libexec_files: [PrivateFile]?
        let revision, version, url, sha256, binary, argument: String
    }
    private static let pins = try! JSONDecoder().decode([String: CompletionPin].self,
        from: Data(PackageResources.ReviewedCompletions_json))
    private var pin: CompletionPin? { Self.pins[storeName] }
    private var completionFiles: [(shell: String, path: String)] {
        [("bash", "etc/bash_completion.d/\(rawValue)"), ("zsh", "share/zsh/site-functions/_\(rawValue)"),
         ("fish", "share/fish/vendor_completions.d/\(rawValue).fish")]
            .filter { pin?.direct_shells?.contains($0.0) ?? true }
    }
    static let tartBinary = "libexec/tart.app/Contents/MacOS/tart"
    func executable(_ path: String) -> Bool {
        if let member = archive?.files.first(where: { $0.to == path }) { return member.executable }
        return path.hasPrefix("bin/") || path == pin?.binary || pin?.libexec_files?.contains { $0.executable && path == "libexec/" + $0.name } == true
    }

    func validFile(_ entry: PreparedGeneration.Entry) -> Bool {
        if entry.kind == "directory" { return true }
        if let target = archive?.links?[entry.path] {
            return entry.kind == "symlink" && entry.target == target
        }
        guard entry.kind == "file", entry.executable == executable(entry.path), entry.owner_writable != true else { return false }
        if let generated = archive?.generated?[entry.path] { return entry.digest == generated.digest }
        guard let archive else { return true }
        let digest = archive.files.first(where: { $0.to == entry.path })?.digest ?? archive.output_digests?[entry.path]
        return digest != nil && entry.digest == digest
    }

    var archiveConflicts: [String] {
        (archive?.conflicts ?? []).flatMap { name in
            [name, "formula." + tap.replacingOccurrences(of: "/", with: ".") + "." + name] + Self.allCases.filter { $0.rawValue == name && $0.tap == tap }.map(\.storeName)
        }
    }

    var conflictsWithCore: Bool {
        archive?.conflicts.contains(rawValue) ?? (tap == "hashicorp/tap")
    }

    init?(storeName: String) {
        guard let formula = Self.allCases.first(where: { $0.storeName == storeName }) else { return nil }
        self = formula
    }

    func files(version: String) -> Set<String> {
        if let archive {
            var paths = Set(archive.files.map(\.to))
            if let generated = archive.generated { paths.formUnion(generated.keys) }
            if let links = archive.links { paths.formUnion(links.keys) }
            paths.formUnion(archive.operations.filter { $0.wrapper != nil }.map(\.to))
            if pin != nil { paths.formUnion(completionFiles.map(\.path)) }
            return paths
        }
        let binaries = Set(executables.map { "bin/" + $0 }).union(pin == nil ? [] : completionFiles.map(\.path))
        if let files = pin?.libexec_files { return binaries.union(files.map { "libexec/" + $0.name }) }
        switch self {
        case .mongoTools:
            let root = "mongodb-database-tools-macos-arm64-\(version).tgz"
            return binaries.union(["LICENSE.md", "README.md", "THIRD-PARTY-NOTICES",
                                   root + ".cdx.json", root + ".sarif.json"])
        case .tart:
            return binaries.union([Self.tartBinary, "libexec/LICENSE", "libexec/tart.app/Contents/Info.plist",
                                   "libexec/tart.app/Contents/Resources/Assets.car", "libexec/tart.app/Contents/Resources/UPW Tart.icns",
                                   "libexec/tart.app/Contents/_CodeSignature/CodeResources", "libexec/tart.app/Contents/embedded.provisionprofile"])
        case .terraform, .packer:
            return binaries.union(completionFiles.map(\.path))
        default:
            return binaries
        }
    }

    func reviewed(digest: String, tag: String, notices: [String]) -> Bool {
        if let archive, digest != archive.sha256 || tag != "tap-" + archive.revision { return false }
        guard let pin else { return true }
        return digest == pin.sha256 && tag == "tap-" + pin.revision
            && completionFiles.allSatisfy { shell, dest in
                let environment = (pin.bun_install == true ? "BUN_INSTALL=bin " : "") + (pin.direct_shells == nil ? "SHELL=\(shell) " : "")
                return notices.contains("Run \(environment)\(pin.binary) \(pin.argument) \(shell) and save stdout to \(dest).")
            }
    }

    func valid(version: String, url: String, tag: String) -> Bool {
        if let archive { return version == archive.version && url == archive.url && tag == "tap-" + archive.revision }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let expectedURL = switch self {
        case .awsSelector: "https://github.com/aws/amazon-ec2-instance-selector/releases/download/v\(version)/ec2-instance-selector-darwin-arm64.tar.gz"
        case .awsRunner: "https://github.com/aws/codecatalyst-runner-cli/releases/download/\(version)/ccr_Darwin_arm64.tar.gz"
        case .tart, .orchard, .tunnelClient: pin?.version == version ? pin!.url : ""
        case .softnet: "https://github.com/openai/softnet/releases/download/\(version)/softnet.tar.gz"
        case .tartGuest: "https://github.com/openai/tart-guest-agent/releases/download/v\(version)/tart-guest-agent-darwin-all.tar.gz"
        case .mongoTools: "https://fastdl.mongodb.org/tools/db/mongodb-database-tools-macos-arm64-\(version).zip"
        default: "https://releases.hashicorp.com/\(rawValue)/\(version)/\(rawValue)_\(version)_darwin_arm64.zip"
        }
        return !expectedURL.isEmpty && parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && url == expectedURL
            && tag.hasPrefix("tap-") && tag.utf8.count == 44
            && tag.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
