import Foundation

enum TapFormula: String, CaseIterable {
    case terraform, packer
    case terraformLS = "terraform-ls"

    case awsSelector = "ec2-instance-selector"
    case awsRunner = "codecatalyst-runner-cli"

    case tart, orchard, softnet
    case tunnelClient = "tunnel-client"
    case tartGuest = "tart-guest-agent"
    case mongoTools = "mongodb-database-tools"

    var tap: String {
        switch self {
        case .awsRunner, .awsSelector: "aws/tap"
        case .tartGuest, .tart, .orchard, .tunnelClient, .softnet: "openai/tools"
        case .mongoTools: "mongodb/brew"
        default: "hashicorp/tap"
        }
    }
    var storeName: String { "tap." + tap.split(separator: "/")[0] + "." + rawValue }
    var executables: Set<String> {
        switch self {
        case .awsRunner: ["ccr"]
        case .mongoTools: ["bsondump", "mongodump", "mongoexport", "mongofiles",
                           "mongoimport", "mongorestore", "mongostat", "mongotop"]
        default: [rawValue]
        }
    }
    var dependencies: [String] { self == .tart ? [Self.softnet.storeName] : [] }
    private struct CompletionPin: Decodable {
        struct PrivateFile: Decodable { let name: String; let executable: Bool }
        let libexec_files: [PrivateFile]?
        let revision, version, url, sha256, binary, argument: String
    }
    private static let pins = try! JSONDecoder().decode([String: CompletionPin].self,
        from: Data(PackageResources.ReviewedCompletions_json))
    private var pin: CompletionPin? { Self.pins[storeName] }
    private var completionFiles: [(shell: String, path: String)] {
        [("bash", "etc/bash_completion.d/\(rawValue)"), ("zsh", "share/zsh/site-functions/_\(rawValue)"),
         ("fish", "share/fish/vendor_completions.d/\(rawValue).fish")]
    }
    static let tartBinary = "libexec/tart.app/Contents/MacOS/tart"
    func executable(_ path: String) -> Bool {
        path.hasPrefix("bin/") || path == pin?.binary || pin?.libexec_files?.contains { $0.executable && path == "libexec/" + $0.name } == true
    }

    var conflictsWithCore: Bool { tap == "hashicorp/tap" }

    init?(storeName: String) {
        guard let formula = Self.allCases.first(where: { $0.storeName == storeName }) else { return nil }
        self = formula
    }

    func files(version: String) -> Set<String> {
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
        guard let pin else { return true }
        return digest == pin.sha256 && tag == "tap-" + pin.revision
            && completionFiles.allSatisfy { shell, dest in
                notices.contains("Run SHELL=\(shell) \(pin.binary) \(pin.argument) \(shell) and save stdout to \(dest).")
            }
    }

    func valid(version: String, url: String, tag: String) -> Bool {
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
