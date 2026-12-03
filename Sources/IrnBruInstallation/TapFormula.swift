import Foundation

enum TapFormula: String, CaseIterable {
    case terraform, packer
    case terraformLS = "terraform-ls"

    case awsSelector = "ec2-instance-selector"
    case awsRunner = "codecatalyst-runner-cli"

    case tart, softnet
    case tartGuest = "tart-guest-agent"
    case mongoTools = "mongodb-database-tools"

    var tap: String {
        switch self {
        case .awsRunner, .awsSelector: "aws/tap"
        case .tartGuest, .tart, .softnet: "openai/tools"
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
    static let tartBinary = "libexec/tart.app/Contents/MacOS/tart"
    func executable(_ path: String) -> Bool {
        path.hasPrefix("bin/") || (self == .tart && path == Self.tartBinary)
    }

    var conflictsWithCore: Bool { tap == "hashicorp/tap" }

    init?(storeName: String) {
        guard let formula = Self.allCases.first(where: { $0.storeName == storeName }) else { return nil }
        self = formula
    }

    func files(version: String) -> Set<String> {
        let binaries = Set(executables.map { "bin/" + $0 })
        switch self {
        case .mongoTools:
            let root = "mongodb-database-tools-macos-arm64-\(version).tgz"
            return binaries.union(["LICENSE.md", "README.md", "THIRD-PARTY-NOTICES",
                                   root + ".cdx.json", root + ".sarif.json"])
        case .tart:
            return binaries.union([Self.tartBinary, "libexec/LICENSE", "libexec/tart.app/Contents/Info.plist",
                                   "libexec/tart.app/Contents/Resources/Assets.car", "libexec/tart.app/Contents/Resources/UPW Tart.icns",
                                   "libexec/tart.app/Contents/_CodeSignature/CodeResources", "libexec/tart.app/Contents/embedded.provisionprofile",
                                   "etc/bash_completion.d/tart", "share/zsh/site-functions/_tart", "share/fish/vendor_completions.d/tart.fish"])
        case .terraform, .packer:
            return binaries.union(["etc/bash_completion.d/\(rawValue)", "share/zsh/site-functions/_\(rawValue)",
                                   "share/fish/vendor_completions.d/\(rawValue).fish"])
        default:
            return binaries
        }
    }

    func reviewed(digest: String, tag: String, notices: [String]) -> Bool {
        guard self == .tart else { return true }
        let shells = [("bash", "etc/bash_completion.d/tart"), ("zsh", "share/zsh/site-functions/_tart"),
                      ("fish", "share/fish/vendor_completions.d/tart.fish")]
        return digest == "a95dda214b5f676298430d665a8174992e6b300dd20c653385b60481ae819ddf"
            && tag == "tap-759ebc58d02ea86a07763335ff1a800ebf4411f6"
            && shells.allSatisfy { shell, dest in
                notices.contains("Run SHELL=\(shell) \(Self.tartBinary) --generate-completion-script \(shell) and save stdout to \(dest).")
            }
    }

    func valid(version: String, url: String, tag: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let expectedURL = switch self {
        case .awsSelector: "https://github.com/aws/amazon-ec2-instance-selector/releases/download/v\(version)/ec2-instance-selector-darwin-arm64.tar.gz"
        case .awsRunner: "https://github.com/aws/codecatalyst-runner-cli/releases/download/\(version)/ccr_Darwin_arm64.tar.gz"
        case .tart: "https://github.com/openai/tart/releases/download/\(version)/tart.tar.gz"
        case .softnet: "https://github.com/openai/softnet/releases/download/\(version)/softnet.tar.gz"
        case .tartGuest: "https://github.com/openai/tart-guest-agent/releases/download/v\(version)/tart-guest-agent-darwin-all.tar.gz"
        case .mongoTools: "https://fastdl.mongodb.org/tools/db/mongodb-database-tools-macos-arm64-\(version).zip"
        default: "https://releases.hashicorp.com/\(rawValue)/\(version)/\(rawValue)_\(version)_darwin_arm64.zip"
        }
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && url == expectedURL
            && tag.hasPrefix("tap-") && tag.utf8.count == 44
            && tag.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
