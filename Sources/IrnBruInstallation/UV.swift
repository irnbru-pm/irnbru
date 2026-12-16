import Foundation

// Pin the exact Developer ID signed files as well as the transport archive.
// The sealer verifies each file against the receipt before activation.
enum UVRelease {
    static let tag = "astral-arm64"
    static let version = "0.13.16"
    static let archive = "6705a3fdf9d789910aeb02bcd0b5aa865c62e7a524c5ef997599f263d98ec94c"
    static let url = "https://github.com/astral-sh/uv/releases/download/\(version)/uv-aarch64-apple-darwin.tar.gz"
    static let binaries = [
        "bin/uv": "b11923505108c3343b5ef9ff14189067a1da3e9efa7cb931d83ad40360b46263",
        "bin/uvx": "f6aabb05ea39e1b28bcf86ad6bafb540a3057b6eaea90bdf41cdbd3801f268df"
    ]

    static func validate(_ manifest: PreparedGeneration, _ id: PreparedGeneration.Identity) throws {
        guard id.name == "uv", id.recipe == "full-bottle-v7", id.version == version,
              id.bottle_url == url, id.bottle_digest == archive, id.dependencies.isEmpty,
              id.keg_only == false, id.service == nil, manifest.entries.count == 3,
              manifest.entries.allSatisfy({ entry in
                  if entry.path == "bin" { return entry.kind == "directory" }
                  return entry.kind == "file" && entry.executable == true && entry.owner_writable != true &&
                      binaries[entry.path] == entry.digest
              }) else { throw BottlePlan.invalid() }
    }
}
