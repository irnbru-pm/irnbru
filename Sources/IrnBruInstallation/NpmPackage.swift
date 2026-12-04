import Foundation

/// Registry names and selectors are data across IPC. Never accept npm options,
/// URLs, local paths, or aliases as worker arguments.
public struct NpmPackage: Sendable {
    public let name: String
    public let spec: String
    public var storeName: String { "npm." + name.replacingOccurrences(of: "/", with: "+") }
    public init(_ spec: String) throws {
        let parts = spec.dropFirst(spec.hasPrefix("@") ? 1 : 0).split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let name = (spec.hasPrefix("@") ? "@" : "") + (parts.first.map(String.init) ?? "")
        let components = name.dropFirst(name.hasPrefix("@") ? 1 : 0).components(separatedBy: "/")
        guard spec.utf8.count <= 384, name.utf8.count <= 124,
              components.count == (name.hasPrefix("@") ? 2 : 1),
              components.allSatisfy({ BottlePlan.validName($0) && !$0.contains("+") && !$0.contains("@") }),
              parts.count == 1 || (!parts[1].isEmpty && parts[1].utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || ".+-^~*<>=| ".utf8.contains($0)
              })) else { throw InstallError.message("Use an npm registry package name, optionally with a version, range or tag.") }
        self.name = name
        self.spec = spec
    }

    public static func fromStoreName(_ key: String) throws -> Self {
        guard key.hasPrefix("npm.") else { throw BottlePlan.invalid() }
        let package = try Self(String(key.dropFirst(4)).replacingOccurrences(of: "+", with: "/"))
        guard package.storeName == key else { throw BottlePlan.invalid() }
        return package
    }

    func exports(_ manifest: PreparedGeneration) throws -> [(String, String)] {
        let module = "lib/node_modules/" + name
        let entries = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.path, $0) })
        let parents = Set(["bin", "lib", "lib/node_modules", (module as NSString).deletingLastPathComponent, module])
        guard entries[module + "/package.json"]?.kind == "file" else { throw BottlePlan.invalid() }
        var links: [(String, String)] = name == "npm" ? [] : [(module, module)]
        for entry in manifest.entries {
            guard entry.owner_writable != true else { throw BottlePlan.invalid() }
            if parents.contains(entry.path), entry.kind == "directory" { continue }
            if entry.path.hasPrefix(module + "/") {
                if entry.kind == "symlink" {
                    guard try manifest.resolve(entry.path, paths: entries, name: storeName).hasPrefix(module + "/") else { throw BottlePlan.invalid() }
                }
                continue
            }
            let command = String(entry.path.dropFirst(4))
            guard entry.path.hasPrefix("bin/"), BottlePlan.validName(command), entry.kind == "symlink" else { throw BottlePlan.invalid() }
            let script = try manifest.resolve(entry.path, paths: entries, name: storeName)
            guard script.hasPrefix(module + "/"), entries[script]?.executable == true else { throw BottlePlan.invalid() }
            if name == "npm" {
                guard ["npm", "npx"].contains(command), script == module + "/bin/" + command + "-cli.js" else { throw BottlePlan.invalid() }
            } else {
                guard !["node", "npm", "npx", "python"].contains(command) else { throw BottlePlan.invalid() }
                links.append((entry.path, entry.path))
            }
        }
        if name == "npm" {
            guard entries["bin/npm"] != nil, entries["bin/npx"] != nil else { throw BottlePlan.invalid() }
        }
        return links
    }
}

extension BottlePlan {
    public func validateNpmRequest(_ npm: NpmPackage) throws {
        guard generations.count == 1, let item = generations.first,
              item.identity.recipe == "npm-global-v1", item.identity.name == npm.storeName else { throw Self.invalid() }
    }
}

extension BottleReview {
    public var npmPackageName: String? { (try? NpmPackage.fromStoreName(requested))?.name }
}
