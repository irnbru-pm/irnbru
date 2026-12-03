import CProcessInfo
import Darwin
import Foundation

enum PixbufCache {
    static let path = "lib/gdk-pixbuf-2.0/2.10.0/loaders.cache"
    static let loaders = "lib/gdk-pixbuf-2.0/2.10.0/loaders/"
    static let providers: Set<String> = ["gdk-pixbuf", "librsvg"]
    static let limit = 256 * 1024

    // GdkPixbuf starts a new module at each blank line. Reconstruct the records,
    // accepting exactly one per requested module and only the upstream ASCII syntax.
    static func records(_ data: Data, modules: Set<String>) throws -> Data {
        guard data.count < limit, data.allSatisfy({ $0 == 10 || (32...126).contains($0) }),
              let output = String(data: data, encoding: .ascii) else { throw BottlePlan.invalid() }
        var expected = Set(modules.map { "\"\($0)\"" })
        var result: [String] = []
        let field = #""(?:[^"\\]|\\.)*""#
        let patterns = [field + " [0-9]+ " + [field, field, field].joined(separator: " "),
                        "(?:" + field + " )*\"\"", "(?:" + field + " )*\"\"", field + " " + field + " [0-9]+"]
        let expressions = try patterns.map { try NSRegularExpression(pattern: "^" + $0 + "$") }
        for block in output.components(separatedBy: "\n\n") {
            let lines = Array(block.split(separator: "\n").drop(while: { $0.hasPrefix("#") }).map(String.init))
            if lines.isEmpty { continue }
            guard lines.count >= 4, expected.remove(lines[0]) != nil else { throw BottlePlan.invalid() }
            for (index, line) in lines.dropFirst().enumerated() {
                guard line.utf8.count <= 8192, expressions[min(index, 3)].firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil else { throw BottlePlan.invalid() }
            }
            result.append(lines.joined(separator: "\n"))
        }
        guard expected.isEmpty else { throw InstallError.message("GdkPixbuf could not load every selected module.") }
        return Data((result.sorted().joined(separator: "\n\n") + "\n\n").utf8)
    }

    static func query(_ query: String, directories: [String], modules: [String], uid: uid_t, gid: gid_t) throws -> Data {
        let profile = """
        (version 1)(deny default)(allow sysctl-read)(allow file-read-metadata)
        (allow file-read* file-map-executable (literal "/") (subpath "/System") (subpath "/usr/lib")
            (literal "/usr/bin/env") (subpath "/private/var/db/dyld")
            \(directories.map { "(subpath \"\($0)\")" }.joined(separator: " ")))
        (allow process-exec (literal "/usr/bin/env") (literal "\(query)"))
        """
        var output = [CChar](repeating: 0, count: PixbufCache.limit)
        let search = "DYLD_LIBRARY_PATH=" + directories.map { $0 + "/lib" }.joined(separator: ":")
        let count = av_query_loaders(query, profile, search, modules.sorted().joined(separator: "\n"), uid, gid, &output, Int32(PixbufCache.limit))
        guard count >= 0 else { throw InstallError.message("Sandboxed GdkPixbuf loader query failed (status \(count)).") }
        return try records(Data(bytes: output, count: Int(count)), modules: Set(modules))
    }
}

extension InstallationStore {
    // Resolve the future active set while holding the publication lock. Sealed files
    // are already readable at versioned paths, even before the first opt link exists.
    func pixbufCache(installing: [BottlePlan.Generation], removing: Set<String>) throws -> Data? {
        let selected = Dictionary(uniqueKeysWithValues: installing.map { ($0.identity.name, $0) })
        guard !PixbufCache.providers.isDisjoint(with: Set(selected.keys).union(removing)) else { return nil }
        let cacheLink = try publicLink(PixbufCache.path)
        guard cacheLink == nil || cacheLink == Self.pixbufTarget else { throw BottlePlan.invalid() }
        var resolved: [String: BottlePlan.Generation] = [:]
        func resolve(_ name: String) throws -> BottlePlan.Generation? {
            if removing.contains(name) { return nil }
            if let value = resolved[name] { return value }
            let value: BottlePlan.Generation
            if let item = selected[name] { value = item }
            else {
                guard let link = try publicLink("opt/" + name) else { return nil }
                let parts = link.components(separatedBy: "/")
                guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]), PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
                let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
                defer { close(fd) }
                let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.manifestLimit(name))
                let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                guard identity.name == name, try manifest.directory == parts[3] else { throw BottlePlan.invalid() }
                try verifyPreparedGeneration(fd, data: data, manifest: manifest)
                value = .init(data: data, manifest: manifest, identity: identity)
            }
            resolved[name] = value
            for dependency in value.identity.dependencies {
                guard try resolve(dependency.name) != nil else { throw BottlePlan.invalid() }
            }
            return value
        }
        guard let gdk = try resolve("gdk-pixbuf") else { return Data() }
        _ = try resolve("librsvg")
        func directory(_ item: BottlePlan.Generation) throws -> String {
            base.path + "/pkg/" + item.identity.name + "/" + (try item.manifest.directory)
        }
        let queryPath = "bin/gdk-pixbuf-query-loaders"
        guard gdk.manifest.entries.contains(where: { $0.path == queryPath && $0.kind == "file" && $0.executable == true }),
              let user = getpwnam("_irnbru_prepare"), (1..<500).contains(user.pointee.pw_uid),
              user.pointee.pw_gid == user.pointee.pw_uid, String(cString: user.pointee.pw_dir) == "/var/empty",
              String(cString: user.pointee.pw_shell) == "/usr/bin/false" else { throw BottlePlan.invalid() }
        let uid = user.pointee.pw_uid, gid = user.pointee.pw_gid
        let query = try directory(gdk) + "/" + queryPath
        let directories = try resolved.values.map(directory).sorted()
        var modules: [String] = []
        for name in PixbufCache.providers.sorted() {
            guard let item = resolved[name] else { continue }
            guard item.identity.preparation_notices?.contains("The installer will regenerate the shared GdkPixbuf loader cache in a read-only, offline sandbox.") == true else {
                throw InstallError.message("Missing reviewed GdkPixbuf loader-cache operation for " + name)
            }
            let inputs = item.manifest.entries.filter { $0.path.hasPrefix(PixbufCache.loaders) && $0.path.hasSuffix(".so") }
            guard !inputs.isEmpty else { throw BottlePlan.invalid() }
            for input in inputs {
                let leaf = String(input.path.dropFirst(PixbufCache.loaders.count))
                guard PreparedGeneration.component(leaf), ["file", "symlink"].contains(input.kind) else { throw BottlePlan.invalid() }
                modules.append(try directory(item) + "/" + input.path)
            }
        }
        guard modules.count <= 128 else { throw BottlePlan.invalid() }
        return try PixbufCache.query(query, directories: directories, modules: modules, uid: uid, gid: gid)
    }

    private static let pixbufTarget = "../../../.irnbru-pixbuf-cache"

    func publishPixbufCache(_ bytes: Data?) throws {
        guard let bytes else { return }
        guard bytes.count < PixbufCache.limit else { throw BottlePlan.invalid() }
        let parts = PixbufCache.path.components(separatedBy: "/")
        let parent = try treeParent(parts, root: root, create: true, protected: true)
        defer { close(parent) }
        let name = parts.last!
        let existing = try publicLink(PixbufCache.path)
        guard existing == nil || existing == Self.pixbufTarget else { throw BottlePlan.invalid() }
        if bytes.isEmpty {
            if existing != nil, unlinkat(parent, name, 0) != 0 { throw Self.failure() }
            guard unlinkat(root, ".irnbru-pixbuf-cache", 0) == 0 || errno == ENOENT else { throw Self.failure() }
        } else {
            let temp = ".bru-cache-" + UUID().uuidString
            defer { unlinkat(root, temp, 0) }
            try treeWrite(temp, parent: root, bytes: bytes, mode: 0o444)
            guard renameat(root, temp, root, ".irnbru-pixbuf-cache") == 0 else { throw Self.failure() }
            if existing == nil, symlinkat(Self.pixbufTarget, parent, name) != 0 { throw Self.failure() }
        }
        guard fsync(root) == 0 else { throw Self.failure() }
        guard fsync(parent) == 0 else { throw Self.failure() }
    }
}
