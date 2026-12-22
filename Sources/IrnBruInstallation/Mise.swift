// Review alongside Native/bru/src/mise.rs. The sealer checks these exact bytes.
enum MiseRelease {
    static let tag = "jdx-arm64"
    static let version = "2026.12.15"
    static let archive = "faabf95980a7394b976e059c09f95d33cc25ea2f7f896950e3d80103bc8520e4"
    static let url = "https://github.com/jdx/mise/releases/download/v\(version)/mise-v\(version)-macos-arm64.tar.gz"
    static let notice = "Install signed mise from jdx/mise. Tools installed through mise are outside IrnBru approval."
    static let directories: Set<String> = ["bin", "lib", "lib/mise", "share", "share/man", "share/man/man1"]
    static let files = [
        "bin/mise": "b49fa1881188ddc1b3e79f4667b8f1584be0749a981c4947d1b677fe20fc1ac9",
        "LICENSE": "4d22d6f9222adef0a45ef895bfdd6f71d6394b1784b1001a4bebb4298b8ddc69",
        "share/man/man1/mise.1": "20d61d1840b34d9e899f76c2353d0d5b6a734bd456526ec67021c04781135e9b",
        "lib/mise/mise-self-update-instructions.toml": "2fa91c86443dd1ccee8b80db0ef48db61f49176f33c881414780eae374f8d49e"
    ]

    static func validate(_ manifest: PreparedGeneration, _ id: PreparedGeneration.Identity) throws {
        guard id.name == "mise", id.recipe == "full-bottle-v7", id.version == version,
              id.bottle_url == url, id.bottle_digest == archive, id.dependencies.isEmpty,
              id.keg_only == false, id.service == nil, id.preparation_notices == [notice],
              manifest.entries.count == directories.count + files.count,
              manifest.entries.allSatisfy({ entry in
                  if directories.contains(entry.path) { return entry.kind == "directory" }
                  guard let digest = files[entry.path] else { return false }
                  return entry.kind == "file" && entry.executable == (entry.path == "bin/mise") &&
                      entry.owner_writable != true && entry.digest == digest
              }) else { throw BottlePlan.invalid() }
    }
}
