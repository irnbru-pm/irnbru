enum MiseRelease {
    static let tag = "jdx-arm64"
    static func url(_ version: String) -> String { "https://github.com/jdx/mise/releases/download/v\(version)/mise-v\(version)-macos-arm64.tar.gz" }
    static let notice = "Install signed mise from jdx/mise. Tools installed through mise are outside IrnBru approval."
    static let directories: Set<String> = ["bin", "lib", "lib/mise", "share", "share/man", "share/man/man1"]
    static let paths: Set<String> = ["bin/mise", "LICENSE", "share/man/man1/mise.1", "lib/mise/mise-self-update-instructions.toml"]

    static func validate(_ manifest: PreparedGeneration, _ id: PreparedGeneration.Identity) throws {
        guard id.name == "mise", id.recipe == "full-bottle-v7", StableVersion(id.version) != nil,
              id.bottle_url == url(id.version), id.dependencies.isEmpty,
              id.keg_only == false, id.service == nil, id.preparation_notices == [notice],
              manifest.entries.count == directories.count + paths.count,
              manifest.entries.allSatisfy({ entry in
                  if directories.contains(entry.path) { return entry.kind == "directory" }
                  guard paths.contains(entry.path) else { return false }
                  return entry.kind == "file" && entry.executable == (entry.path == "bin/mise") &&
                      entry.owner_writable != true
              }) else { throw BottlePlan.invalid() }
    }
}
