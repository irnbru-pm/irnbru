import Foundation

enum TerraformTap {
    static let storeName = "tap.hashicorp.terraform"
    static let files: Set<String> = ["bin/terraform", "etc/bash_completion.d/terraform",
        "share/zsh/site-functions/_terraform", "share/fish/vendor_completions.d/terraform.fish"]

    static func valid(version: String, url: String, tag: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
            && url == "https://releases.hashicorp.com/terraform/\(version)/terraform_\(version)_darwin_arm64.zip"
            && tag.hasPrefix("tap-") && tag.utf8.count == 44
            && tag.utf8.dropFirst(4).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
