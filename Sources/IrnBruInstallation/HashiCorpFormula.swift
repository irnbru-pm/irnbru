import Foundation

enum HashiCorpFormula: String, CaseIterable {
    case terraform, packer
    case terraformLS = "terraform-ls"

    var storeName: String { "tap.hashicorp." + rawValue }

    init?(storeName: String) {
        guard let formula = Self.allCases.first(where: { $0.storeName == storeName }) else { return nil }
        self = formula
    }

    var files: Set<String> {
        let binary = "bin/" + rawValue
        if self == .terraformLS { return [binary] }
        return [binary, "etc/bash_completion.d/\(rawValue)", "share/zsh/site-functions/_\(rawValue)",
                "share/fish/vendor_completions.d/\(rawValue).fish"]
    }

    func valid(version: String, url: String, tag: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && url == "https://releases.hashicorp.com/\(rawValue)/\(version)/\(rawValue)_\(version)_darwin_arm64.zip"
            && tag.hasPrefix("tap-") && tag.utf8.count == 44
            && tag.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
