import Foundation

/// Only a versioned remote package is accepted across installer IPC.
public struct GoTool: Sendable {
    public let path: String
    public let spec: String
    public var storeName: String { Self.storeName(path) }
    static let packageIndex = "https://pkg.go.dev/"

    init(_ spec: String) throws {
        let parts = spec.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, Self.validPath(String(parts[0])),
              !parts[1].isEmpty, parts[1].utf8.count <= 512,
              parts[1].utf8.allSatisfy({ Self.pathByte($0) || $0 == 47 }) else {
            throw InstallError.message("Use a versioned Go command path.")
        }
        self.path = String(parts[0])
        self.spec = spec
    }

    static func storeName(_ path: String) -> String {
        "go." + TreeManifest.hash(Data(path.utf8))
    }

    private static func pathByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || "._-~+".utf8.contains(byte)
    }

    private static func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.utf8.count <= 1024, let host = parts.first, host.contains("."),
              !host.hasPrefix("."), !host.hasPrefix("-") else { return false }
        return parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("...") && $0.utf8.allSatisfy(pathByte)
        }
    }

    static func validate(_ manifest: PreparedGeneration, identity: PreparedGeneration.Identity) throws {
        guard let path = identity.goPackagePath, validPath(path), storeName(path) == identity.name,
              identity.dependencies.isEmpty, identity.keg_only == false, identity.bottle_tag == "go",
              identity.version.hasPrefix("v"), identity.preparation_digest == identity.bottle_digest,
              manifest.entries.count == 2,
              manifest.entries.contains(where: { $0.path == "bin" && $0.kind == "directory" }),
              manifest.entries.contains(where: { entry in
                  let name = entry.path.dropFirst(4)
                  return entry.path.hasPrefix("bin/") && !name.isEmpty && !name.hasPrefix(".") &&
                      name.utf8.allSatisfy(pathByte) && entry.kind == "file" &&
                      entry.executable == true && entry.owner_writable != true
              }) else { throw BottlePlan.invalid() }
    }
}

extension PreparedGeneration.Identity {
    var goPackagePath: String? {
        guard recipe == "go-tool-v1", bottle_url.hasPrefix(GoTool.packageIndex) else { return nil }
        return String(bottle_url.dropFirst(GoTool.packageIndex.count))
    }
}

extension BottleReview {
    public var goPackagePath: String? {
        packages.count == 1 ? packages.first?.goPackagePath : nil
    }
}
