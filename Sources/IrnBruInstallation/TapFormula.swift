import Foundation

enum TapFormula: String, CaseIterable {
    case terraform, packer
    case terraformLS = "terraform-ls"

    case awsRunner = "codecatalyst-runner-cli"

    var tap: String { self == .awsRunner ? "aws/tap" : "hashicorp/tap" }
    var storeName: String { "tap." + tap.split(separator: "/")[0] + "." + rawValue }
    var executable: String { self == .awsRunner ? "ccr" : rawValue }
    var conflictsWithCore: Bool { self != .awsRunner }

    init?(storeName: String) {
        guard let formula = Self.allCases.first(where: { $0.storeName == storeName }) else { return nil }
        self = formula
    }

    var files: Set<String> {
        let binary = "bin/" + executable
        if self == .terraformLS || self == .awsRunner { return [binary] }
        return [binary, "etc/bash_completion.d/\(rawValue)", "share/zsh/site-functions/_\(rawValue)",
                "share/fish/vendor_completions.d/\(rawValue).fish"]
    }

    func valid(version: String, url: String, tag: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let expectedURL = self == .awsRunner
            ? "https://github.com/aws/codecatalyst-runner-cli/releases/download/\(version)/ccr_Darwin_arm64.tar.gz"
            : "https://releases.hashicorp.com/\(rawValue)/\(version)/\(rawValue)_\(version)_darwin_arm64.zip"
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && url == expectedURL
            && tag.hasPrefix("tap-") && tag.utf8.count == 44
            && tag.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
