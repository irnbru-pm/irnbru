import CProcessInfo
import Darwin
import Foundation

enum GLibIndex: String, Codable, CaseIterable {
    case schemas, modules

    var directory: String { self == .schemas ? "share/glib-2.0/schemas" : "lib/gio/modules" }
    var filename: String { self == .schemas ? "gschemas.compiled" : "giomodule.cache" }
    var path: String { directory + "/" + filename }
    var stored: String { ".irnbru-glib-" + rawValue }
    var target: String { "../../../" + stored }
    var tool: String { self == .schemas ? "bin/glib-compile-schemas" : "bin/gio-querymodules" }
    static let limit = 8 * 1024 * 1024

    func accepts(_ name: String) -> Bool {
        guard PreparedGeneration.component(name) else { return false }
        switch self {
        case .schemas: return [".gschema.xml", ".gschema.override", ".enums.xml"].contains { name.hasSuffix($0) }
        case .modules: return name.hasPrefix("lib") && name.hasSuffix(".so")
        }
    }

    func validate(_ data: Data, inputs: Set<String>? = nil) throws {
        guard data.count <= Self.limit else { throw BottlePlan.invalid() }
        if data.isEmpty { return }
        if self == .schemas {
            guard data.count >= 24 && data.starts(with: Data("GVariant".utf8)) else { throw BottlePlan.invalid() }
        } else {
            guard let text = String(data: data, encoding: .ascii) else { throw BottlePlan.invalid() }
            var seen = Set<String>()
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, accepts(String(parts[0])), seen.insert(String(parts[0])).inserted,
                      inputs?.contains(String(parts[0])) != false,
                      parts[1].utf8.allSatisfy({ (32...126).contains($0) }) else { throw BottlePlan.invalid() }
            }
        }
    }
}

extension InstallationStore {
    func activeGeneration(_ name: String) throws -> BottlePlan.Generation? {
        guard BottlePlan.validName(name), let link = try publicLink("opt/" + name) else { return nil }
        let parts = link.components(separatedBy: "/")
        guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]),
              PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
        let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
        defer { close(fd) }
        let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.manifestLimit(name))
        let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
        guard identity.name == name, try manifest.directory == parts[3] else { throw BottlePlan.invalid() }
        try verifyPreparedGeneration(fd, data: data, manifest: manifest)
        return .init(data: data, manifest: manifest, identity: identity)
    }

    // The publication lock fixes the selected future opt targets throughout the query.
    func glibIndexes(installing: [BottlePlan.Generation], removing: Set<String>, changes: Set<String>) throws -> [GLibIndex: Data]? {
        let indexes = GLibIndex.allCases.filter { index in
            changes.contains("opt/glib") || changes.contains { path in
                path.hasPrefix(index.directory + "/") && index.accepts(String(path.dropFirst(index.directory.count + 1)))
            }
        }
        guard !indexes.isEmpty else { return nil }
        let publicPaths = try BottlePlan.publicLinks(installing)
        let selected = Dictionary(uniqueKeysWithValues: installing.map { ($0.identity.name, $0) })
        var resolved = selected
        func resolve(_ name: String) throws -> BottlePlan.Generation {
            if let generation = resolved[name] { return generation }
            guard !removing.contains(name), let generation = try activeGeneration(name) else { throw BottlePlan.invalid() }
            resolved[name] = generation
            return generation
        }
        func keg(_ generation: BottlePlan.Generation) throws -> String {
            try base.path + "/pkg/" + generation.identity.name + "/" + generation.manifest.directory
        }
        var result: [GLibIndex: Data] = [:]
        var manifests: [String: [String: PreparedGeneration.Entry]] = [:]
        for index in indexes {
            let existing = try publicLink(index.path)
            guard existing == nil || existing == index.target else { throw BottlePlan.invalid() }
            var inputs: [String: String] = [:]
            var providers = Set<String>()
            func include(_ generation: BottlePlan.Generation, _ relative: String, _ leaf: String) throws {
                let name = generation.identity.name
                if manifests[name] == nil {
                    manifests[name] = Dictionary(uniqueKeysWithValues: generation.manifest.entries.map { ($0.path, $0) })
                }
                let entries = manifests[name]!
                let target = try generation.manifest.resolve(relative, paths: entries, name: generation.identity.name)
                guard entries[target]?.kind == "file", inputs[leaf] == nil else { throw BottlePlan.invalid() }
                inputs[leaf] = try keg(generation) + "/" + target
                providers.insert(generation.identity.name)
            }
            let leaves: [String]
            do { leaves = try FileManager.default.contentsOfDirectory(atPath: base.path + "/" + index.directory) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { leaves = [] }
            for leaf in leaves where index.accepts(leaf) {
                let path = index.directory + "/" + leaf
                guard let link = try publicLink(path) else { throw BottlePlan.invalid() }
                let fields = link.components(separatedBy: "/")
                guard fields.count == 6 + path.components(separatedBy: "/").count,
                      fields.prefix(4).elementsEqual(["..", "..", "..", "pkg"]),
                      BottlePlan.validName(fields[4]), PreparedGeneration.component(fields[5]),
                      fields.dropFirst(6).joined(separator: "/") == path else { throw BottlePlan.invalid() }
                let name = fields[4]
                if selected[name] != nil || removing.contains(name) { continue }
                let generation = try resolve(name)
                guard try generation.manifest.directory == fields[5] else { throw BottlePlan.invalid() }
                try include(generation, path, leaf)
            }
            for generation in installing {
                let prefix = index.directory + "/"
                for entry in generation.manifest.entries where entry.path.hasPrefix(prefix) && publicPaths[entry.path] != nil {
                    let leaf = String(entry.path.dropFirst(prefix.count))
                    if index.accepts(leaf) { try include(generation, entry.path, leaf) }
                }
            }
            if inputs.isEmpty {
                if existing != nil { result[index] = Data() }
                continue
            }
            let glib = try resolve("glib")
            guard glib.manifest.entries.contains(where: { $0.path == index.tool && $0.kind == "file" && $0.executable == true }) else {
                throw BottlePlan.invalid()
            }
            var closure = Set<String>()
            var pending = Array(providers.union(["glib"]))
            while let name = pending.popLast() {
                if closure.insert(name).inserted { pending += try resolve(name).identity.dependencies.map(\.name) }
            }
            let directories = try closure.sorted().map { try keg(resolve($0)) }
            result[index] = try generateGLibIndex(index, tool: keg(glib) + "/" + index.tool, directories: directories, inputs: inputs)
        }
        return result.isEmpty ? nil : result
    }

    private func generateGLibIndex(_ index: GLibIndex, tool: String, directories: [String], inputs: [String: String]) throws -> Data {
        guard inputs.count <= 4096,
              ([base.path, tool] + directories).allSatisfy({ !$0.contains(where: { "\"\\:\r\n".contains($0) }) }) else {
            throw BottlePlan.invalid()
        }
        let uid: uid_t, gid: gid_t
        if owner == 0 {
            guard let user = getpwnam(PreparationAccount.name), (1..<500).contains(user.pointee.pw_uid),
                  user.pointee.pw_gid == user.pointee.pw_uid, String(cString: user.pointee.pw_dir) == "/var/empty",
                  String(cString: user.pointee.pw_shell) == "/usr/bin/false" else { throw BottlePlan.invalid() }
            uid = user.pointee.pw_uid
            gid = user.pointee.pw_gid
        } else {
            uid = owner
            gid = getgid()
        }
        let name = ".bru-glib-" + UUID().uuidString
        let scratch = base.path + "/" + name
        guard mkdirat(root, name, 0o700) == 0 else { throw Self.failure() }
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let fd = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        for (leaf, target) in inputs {
            guard symlinkat(target, fd, leaf) == 0 else { throw Self.failure() }
        }
        guard fchown(fd, owner, gid) == 0, fchmod(fd, 0o770) == 0 else { throw Self.failure() }
        let profile = """
        (version 1)(deny default)(allow sysctl-read)(allow file-read-metadata)
        (allow file-read* file-map-executable (literal "/") (subpath "/System") (subpath "/usr/lib")
            (literal "/usr/bin/env") (subpath "/private/var/db/dyld")
            \(directories.map { "(subpath \"\($0)\")" }.joined(separator: " ")))
        (allow file-read* (subpath "\(scratch)"))
        (allow file-write* (literal "\(scratch)/\(index.filename)")
            (regex #"^\(NSRegularExpression.escapedPattern(for: scratch + "/" + index.filename))[.][A-Za-z0-9]+$"))
        (allow process-exec (literal "/usr/bin/env") (literal "\(tool)"))
        """
        let search = "DYLD_LIBRARY_PATH=" + directories.map { $0 + "/lib" }.joined(separator: ":")
        let arguments = index == .schemas ? "--strict\n" + scratch : scratch
        var output = [CChar](repeating: 0, count: 4096)
        let count = av_run_index_tool(tool, profile, search, arguments, uid, gid, &output, Int32(output.count))
        guard count >= 0 else { throw InstallError.message("Sandboxed GLib \(index.rawValue) index failed (status \(count)).") }
        let bytes = try treeRead(index.filename, parent: fd, size: nil, mode: nil, limit: GLibIndex.limit)
        try index.validate(bytes, inputs: Set(inputs.keys))
        return bytes
    }

    func publishGLibIndexes(_ indexes: [GLibIndex: Data]?) throws {
        for (index, bytes) in indexes ?? [:] {
            try index.validate(bytes)
            let existing = try publicLink(index.path)
            guard existing == nil || existing == index.target else { throw BottlePlan.invalid() }
            if bytes.isEmpty {
                if existing != nil { try replacePublicLink(index.path, target: nil) }
                guard unlinkat(root, index.stored, 0) == 0 || errno == ENOENT else { throw Self.failure() }
            } else {
                let temporary = ".bru-cache-" + UUID().uuidString
                defer { _ = unlinkat(root, temporary, 0) }
                try treeWrite(temporary, parent: root, bytes: bytes, mode: 0o444)
                guard renameat(root, temporary, root, index.stored) == 0 else { throw Self.failure() }
                if existing == nil { try replacePublicLink(index.path, target: index.target) }
            }
            guard fsync(root) == 0 else { throw Self.failure() }
        }
    }
}
