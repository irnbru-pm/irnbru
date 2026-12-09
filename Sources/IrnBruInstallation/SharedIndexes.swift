import CProcessInfo
import Darwin
import Foundation

enum SharedIndex: String, Codable, CaseIterable {
    case schemas, modules, gtkIcons, gtkInput, mime, desktop, docbook, info

    var directory: String {
        switch self {
        case .schemas: "share/glib-2.0/schemas"
        case .modules: "lib/gio/modules"
        case .gtkIcons: "share/icons/hicolor"
        case .gtkInput: "lib/gtk-3.0/3.0.0"
        case .mime: "share/mime"
        case .desktop: "share/applications"
        case .docbook: "etc/xml"
        case .info: "share/info"
        }
    }
    var filename: String {
        switch self {
        case .schemas: "gschemas.compiled"
        case .modules: "giomodule.cache"
        case .gtkIcons: "icon-theme.cache"
        case .gtkInput: "immodules.cache"
        case .mime: "mime.cache"
        case .desktop: "mimeinfo.cache"
        case .docbook: "catalog"
        case .info: "dir"
        }
    }
    var path: String { directory + "/" + filename }
    var stored: String {
        switch self {
        case .gtkIcons: ".irnbru-gtk-icons"
        case .gtkInput: ".irnbru-gtk-input"
        case .mime: MIMEIndex.archive
        case .desktop: ".irnbru-desktop-index"
        case .docbook: ".irnbru-xml-catalog"
        case .info: ".irnbru-info-dir"
        case .schemas, .modules: ".irnbru-glib-" + rawValue
        }
    }
    var target: String {
        if self == .mime { return MIMEIndex.target(filename) }
        return String(repeating: "../", count: directory.components(separatedBy: "/").count) + stored
    }
    var tools: [(package: String, path: String)] {
        switch self {
        case .schemas: [("glib", "bin/glib-compile-schemas")]
        case .modules: [("glib", "bin/gio-querymodules")]
        case .gtkIcons: [("gtk4", "bin/gtk4-update-icon-cache"), ("gtk+3", "bin/gtk3-update-icon-cache")]
        case .gtkInput: [("gtk+3", "bin/gtk-query-immodules-3.0")]
        case .mime: [("shared-mime-info", "bin/update-mime-database")]
        case .desktop: [("desktop-file-utils", "bin/update-desktop-database")]
        case .docbook: []
        case .info: [("texinfo", "bin/install-info")]
        }
    }
    var acceptsSubdirectories: Bool { self == .gtkIcons || self == .mime || self == .desktop }
    static let limit = 8 * 1024 * 1024

    func accepts(_ name: String) -> Bool {
        if self == .gtkIcons {
            let parts = name.components(separatedBy: "/")
            return name == "index.theme" || (parts.count > 1 && parts.allSatisfy(PreparedGeneration.component) &&
                [".png", ".svg", ".xpm", ".icon"].contains { name.hasSuffix($0) })
        }
        if self == .mime {
            guard name.hasPrefix("packages/") else { return false }
            let file = String(name.dropFirst("packages/".count))
            return PreparedGeneration.component(file) && file.hasSuffix(".xml")
        }
        if self == .desktop {
            return name.components(separatedBy: "/").allSatisfy(PreparedGeneration.component) && name.hasSuffix(".desktop")
        }
        guard PreparedGeneration.component(name) else { return false }
        switch self {
        case .schemas: return [".gschema.xml", ".gschema.override", ".enums.xml"].contains { name.hasSuffix($0) }
        case .modules: return name.hasPrefix("lib") && name.hasSuffix(".so")
        case .info: return name.hasSuffix(".info") || name.hasSuffix(".info.gz")
        case .docbook, .gtkIcons, .gtkInput, .mime, .desktop: return false
        }
    }

    func validate(_ data: Data, inputs: Set<String>? = nil) throws {
        guard data.count <= Self.limit else { throw BottlePlan.invalid() }
        if data.isEmpty { return }
        switch self {
        case .schemas:
            guard data.count >= 24 && data.starts(with: Data("GVariant".utf8)) else { throw BottlePlan.invalid() }
        case .gtkIcons:
            guard data.count >= 16, data.prefix(4).elementsEqual([0, 1, 0, 0]) else { throw BottlePlan.invalid() }
            for word in [data.dropFirst(4).prefix(4), data.dropFirst(8).prefix(4)] {
                let offset = word.reduce(0) { ($0 << 8) | Int($1) }
                guard offset >= 12, offset % 4 == 0, offset <= data.count - 4 else { throw BottlePlan.invalid() }
            }
        case .modules:
            guard let text = String(data: data, encoding: .ascii) else { throw BottlePlan.invalid() }
            var seen = Set<String>()
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, accepts(String(parts[0])), seen.insert(String(parts[0])).inserted,
                      inputs?.contains(String(parts[0])) != false,
                      parts[1].utf8.allSatisfy({ (32...126).contains($0) }) else { throw BottlePlan.invalid() }
            }
        case .gtkInput:
            try GTKInputCache.validate(data, modules: inputs)
        case .desktop:
            let ids = inputs.map { Set($0.map { $0.replacingOccurrences(of: "/", with: "-") }) }
            guard let text = String(data: data, encoding: .utf8) else { throw BottlePlan.invalid() }
            let lines = text.split(separator: "\n")
            guard lines.first == "[MIME Cache]" else { throw BottlePlan.invalid() }
            var seen = Set<String>()
            for line in lines.dropFirst() {
                let fields = line.split(separator: "=", maxSplits: 1)
                guard fields.count == 2, MIMEIndex.validType(String(fields[0])), seen.insert(String(fields[0])).inserted,
                      fields[1].hasSuffix(";") else { throw BottlePlan.invalid() }
                for id in fields[1].dropLast().split(separator: ";", omittingEmptySubsequences: false) {
                    guard PreparedGeneration.component(String(id)), id.hasSuffix(".desktop"),
                          ids?.contains(String(id)) != false else { throw BottlePlan.invalid() }
                }
            }
        case .mime:
            _ = try MIMEIndex.decode(data)
        case .info:
            guard data.range(of: Data("* Menu:".utf8)) != nil, !data.contains(0) else { throw BottlePlan.invalid() }
        case .docbook:
            guard data.range(of: Data("urn:oasis:names:tc:entity:xmlns:xml:catalog".utf8)) != nil else { throw BottlePlan.invalid() }
        }
    }
}

extension InstallationStore {
    func indexWorkerIdentity() throws -> (uid: uid_t, gid: gid_t) {
        if owner != 0 { return (owner, getgid()) }
        guard let user = getpwnam(PreparationAccount.name), (1..<500).contains(user.pointee.pw_uid),
              user.pointee.pw_gid == user.pointee.pw_uid, String(cString: user.pointee.pw_dir) == "/var/empty",
              String(cString: user.pointee.pw_shell) == "/usr/bin/false" else { throw BottlePlan.invalid() }
        return (user.pointee.pw_uid, user.pointee.pw_gid)
    }

    func activeGeneration(_ name: String) throws -> BottlePlan.Generation? {
        guard BottlePlan.validName(name), let link = try publicLink("opt/" + name) else { return nil }
        let parts = link.components(separatedBy: "/")
        guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]),
              PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
        let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
        defer { close(fd) }
        let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
        let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
        guard identity.name == name, try manifest.directory == parts[3] else { throw BottlePlan.invalid() }
        try verifyPreparedGeneration(fd, data: data, manifest: manifest)
        return .init(data: data, manifest: manifest, identity: identity)
    }

    // The publication lock fixes the selected future opt targets throughout the query.
    func sharedIndexes(installing: [BottlePlan.Generation], removing: Set<String>, changes: Set<String>) throws -> [SharedIndex: Data]? {
        let indexes = SharedIndex.allCases.filter { index in
            if index == .docbook { return DocumentationIndex.providers.contains { changes.contains("opt/" + $0) } }
            return index.tools.contains(where: { changes.contains("opt/" + $0.package) }) || changes.contains { path in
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
        var result: [SharedIndex: Data] = [:]
        var manifests: [String: [String: PreparedGeneration.Entry]] = [:]
        for index in indexes {
            let existing = try publicLink(index.path)
            guard existing == nil || existing == index.target else { throw BottlePlan.invalid() }
            if index == .docbook {
                let providers = try DocumentationIndex.providers.compactMap { name -> BottlePlan.Generation? in
                    if removing.contains(name) { return nil }
                    if let generation = selected[name] { return generation }
                    return try activeGeneration(name)
                }
                let catalog = try DocumentationIndex.catalog(providers: providers, base: base)
                if !catalog.isEmpty || existing != nil { result[index] = catalog }
                continue
            }
            if index == .gtkInput {
                if removing.contains("gtk+3") {
                    if existing != nil { result[index] = Data() }
                    continue
                }
                let provider = try resolve("gtk+3")
                guard provider.identity.preparation_notices?.contains(
                    "The installer will generate the GTK 3 input method cache from its sealed modules."
                ) == true else { throw BottlePlan.invalid() }
                let path = index.tools[0].path
                guard provider.manifest.entries.contains(where: { $0.path == path && $0.kind == "file" && $0.executable == true }) else {
                    throw BottlePlan.invalid()
                }
                let directory = try keg(provider)
                let prefix = index.directory + "/immodules/"
                var modules = Set<String>()
                for entry in provider.manifest.entries where entry.path.hasPrefix(prefix) && entry.path.hasSuffix(".so") {
                    let leaf = String(entry.path.dropFirst(prefix.count))
                    guard leaf.hasPrefix("im-"), PreparedGeneration.component(leaf), entry.kind == "file" else {
                        throw BottlePlan.invalid()
                    }
                    modules.insert(directory + "/" + entry.path)
                }
                var closure: Set<String> = ["gtk+3"]
                var pending = provider.identity.dependencies.map(\.name)
                while let name = pending.popLast() {
                    if closure.insert(name).inserted { pending += try resolve(name).identity.dependencies.map(\.name) }
                }
                let directories = try closure.sorted().map { try keg(resolve($0)) }
                let (uid, gid) = try indexWorkerIdentity()
                result[index] = try GTKInputCache.generate(query: directory + "/" + path, directories: directories,
                                                           modules: modules, uid: uid, gid: gid)
                continue
            }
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
            for leaf in try sharedIndexInputs(index) {
                let path = index.directory + "/" + leaf
                guard let link = try publicLink(path) else { throw BottlePlan.invalid() }
                let fields = link.components(separatedBy: "/")
                let parts = path.components(separatedBy: "/")
                let package = parts.count
                guard fields.count == package + 2 + parts.count,
                      fields.prefix(package - 1).allSatisfy({ $0 == ".." }), fields[package - 1] == "pkg",
                      BottlePlan.validName(fields[package]), PreparedGeneration.component(fields[package + 1]),
                      fields.suffix(parts.count).elementsEqual(parts) else { throw BottlePlan.invalid() }
                let name = fields[package]
                if selected[name] != nil || removing.contains(name) { continue }
                let generation = try resolve(name)
                guard try generation.manifest.directory == fields[package + 1] else { throw BottlePlan.invalid() }
                try include(generation, path, leaf)
            }
            for generation in installing {
                let prefix = index.directory + "/"
                for entry in generation.manifest.entries where entry.path.hasPrefix(prefix) && publicPaths[entry.path] != nil {
                    let leaf = String(entry.path.dropFirst(prefix.count))
                    if index.accepts(leaf) { try include(generation, entry.path, leaf) }
                }
            }
            if inputs.isEmpty || (index == .gtkIcons && inputs["index.theme"] == nil) {
                if existing != nil {
                    if index == .mime { _ = try mimePublicationLinks(next: []) }
                    result[index] = Data()
                }
                continue
            }
            let tool = try index.tools.first { tool in
                guard !removing.contains(tool.package) else { return false }
                return try selected[tool.package] != nil || publicLink("opt/" + tool.package) != nil
            }
            guard let tool else {
                if !index.acceptsSubdirectories && index != .info { throw BottlePlan.invalid() }
                if existing != nil {
                    if index == .mime { _ = try mimePublicationLinks(next: []) }
                    result[index] = Data()
                }
                continue
            }
            let compiler = try resolve(tool.package)
            if manifests[tool.package] == nil {
                manifests[tool.package] = Dictionary(uniqueKeysWithValues: compiler.manifest.entries.map { ($0.path, $0) })
            }
            let entries = manifests[tool.package]!
            let executable = try compiler.manifest.resolve(tool.path, paths: entries, name: tool.package)
            guard entries[executable]?.kind == "file", entries[executable]?.executable == true else {
                throw BottlePlan.invalid()
            }
            var closure = Set<String>()
            var pending = index == .modules || index == .schemas ? Array(providers.union([tool.package])) : [tool.package]
            while let name = pending.popLast() {
                if closure.insert(name).inserted { pending += try resolve(name).identity.dependencies.map(\.name) }
            }
            let directories = try closure.sorted().map { try keg(resolve($0)) }
            let readable = try providers.subtracting(closure).sorted().map { try keg(resolve($0)) }
            result[index] = try generateSharedIndex(index, tool: keg(compiler) + "/" + executable,
                                                    directories: directories, readable: readable, inputs: inputs)
        }
        return result.isEmpty ? nil : result
    }

    private func sharedIndexInputs(_ index: SharedIndex) throws -> [String] {
        var paths: [String] = []
        func collect(_ relative: String) throws {
            let directory = index.directory + relative
            let leaves: [String]
            do { leaves = try FileManager.default.contentsOfDirectory(atPath: base.path + "/" + directory) }
            catch let error as CocoaError where relative.isEmpty && error.code == .fileReadNoSuchFile { return }
            let fd = try treeParent(directory.components(separatedBy: "/") + ["unused"], root: root, create: false, protected: true)
            defer { close(fd) }
            for name in leaves where PreparedGeneration.component(name) {
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.failure() }
                let leaf = relative.isEmpty ? name : String(relative.dropFirst()) + "/" + name
                if index.acceptsSubdirectories && info.st_mode & S_IFMT == S_IFDIR,
                   index != .mime || leaf == "packages" { try collect("/" + leaf) }
                else if index.accepts(leaf) { paths.append(leaf) }
            }
        }
        try collect("")
        return paths
    }

    private func generateSharedIndex(_ index: SharedIndex, tool: String, directories: [String],
                                     readable: [String], inputs: [String: String]) throws -> Data {
        guard inputs.count <= (index.acceptsSubdirectories ? 16384 : 4096),
              ([base.path, tool] + directories + readable).allSatisfy({ !$0.contains(where: { "\"\\:\r\n".contains($0) }) }) else {
            throw BottlePlan.invalid()
        }
        let (uid, gid) = try indexWorkerIdentity()
        let name = ".bru-index-" + UUID().uuidString
        let scratch = base.path + "/" + name
        guard mkdirat(root, name, 0o700) == 0 else { throw Self.failure() }
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let fd = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        for (leaf, target) in inputs {
            let parts = leaf.components(separatedBy: "/")
            let parent = try treeParent(parts, root: fd, create: true, protected: true)
            defer { close(parent) }
            guard symlinkat(target, parent, parts.last!) == 0 else { throw Self.failure() }
        }
        guard fchown(fd, owner, gid) == 0, fchmod(fd, 0o770) == 0 else { throw Self.failure() }
        let outputPath: String
        let outputFD: Int32
        if index == .info {
            outputPath = scratch + "/index-output"
            outputFD = try directory("index-output", at: fd)
        } else {
            outputPath = scratch
            outputFD = fd
        }
        defer { if outputFD != fd { close(outputFD) } }
        if index == .info {
            guard fchown(outputFD, owner, gid) == 0, fchmod(outputFD, 0o770) == 0 else { throw Self.failure() }
        }
        // Recent desktop-file-utils also emits an intent cache in its output directory.
        let scratchOutputs = index == .desktop ? [index.filename, "intent.cache"] : [index.filename]
        let writableOutputs = scratchOutputs.map { filename in
            """
            (literal "\(scratch)/\(filename)" "\(scratch)/.\(filename)")
            (regex #"^\(NSRegularExpression.escapedPattern(for: scratch + "/" + filename))[.][A-Za-z0-9]+$")
            """
        }.joined(separator: "\n")
        let outputPolicy: String
        switch index {
        case .mime: outputPolicy = "(allow file-write* (subpath \"\(scratch)\"))(deny file-write* (subpath \"\(scratch)/packages\"))"
        case .info: outputPolicy = "(allow file-write* (subpath \"\(outputPath)\"))"
        default: outputPolicy = "(allow file-write* \(writableOutputs))"
        }
        let compressedInfo = index == .info && inputs.keys.contains { $0.hasSuffix(".gz") }
        let gzip = compressedInfo ? "(literal \"/usr/bin/gzip\")" : ""
        let emptyInput = index == .info ? "(literal \"/dev/null\")" : ""
        let profile = """
        (version 1)(deny default)(allow sysctl-read)(allow file-read-metadata)
        (allow file-read* file-map-executable (literal "/") (subpath "/System") (subpath "/usr/lib")
            (literal "/usr/bin/env") \(gzip) (subpath "/private/var/db/dyld")
            \(directories.map { "(subpath \"\($0)\")" }.joined(separator: " ")))
        (allow file-read* (subpath "\(scratch)") \(emptyInput) \(readable.map { "(subpath \"\($0)\")" }.joined(separator: " ")))
        \(outputPolicy)
        (allow process-exec (literal "/usr/bin/env") (literal "\(tool)") \(gzip))
        """
        let search = "DYLD_LIBRARY_PATH=" + directories.map { $0 + "/lib" }.joined(separator: ":")
        let invocations: [String]
        switch index {
        case .schemas: invocations = ["--strict\n" + scratch]
        case .modules, .mime, .desktop: invocations = [scratch]
        case .gtkIcons: invocations = ["--force\n--index-only\n" + scratch]
        case .info:
            invocations = try infoIndexInvocations(in: scratch, parent: fd, output: outputPath + "/dir",
                                                   inputs: inputs, profile: profile, uid: uid, gid: gid)
        case .docbook, .gtkInput: throw BottlePlan.invalid()
        }
        var output = [CChar](repeating: 0, count: 4096)
        for arguments in invocations {
            let count = av_run_index_tool(tool, profile, search, arguments, uid, gid, &output, Int32(output.count))
            guard count >= 0 else { throw InstallError.message("Sandboxed \(index.filename) generation failed (status \(count)).") }
        }
        if index == .mime { return try collectMIMEIndex(in: scratch, fd: fd) }
        if index == .info {
            var info = stat()
            if fstatat(outputFD, index.filename, &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { return Data() }
        }
        let bytes = try treeRead(index.filename, parent: outputFD, size: nil, mode: nil, limit: SharedIndex.limit)
        try index.validate(bytes, inputs: Set(inputs.keys))
        return bytes
    }

    func publishSharedIndexes(_ indexes: [SharedIndex: Data]?) throws {
        for (index, bytes) in indexes ?? [:] {
            if index == .mime {
                try publishMIMEIndex(bytes)
                continue
            }
            try index.validate(bytes)
            let existing = try publicLink(index.path)
            guard existing == nil || existing == index.target else { throw BottlePlan.invalid() }
            if bytes.isEmpty {
                if existing != nil { try replacePublicLink(index.path, target: nil) }
                guard unlinkat(root, index.stored, 0) == 0 || errno == ENOENT else { throw Self.failure() }
            } else {
                // GTK rejects a cache older than its theme directory.
                if existing == nil { try replacePublicLink(index.path, target: index.target) }
                let temporary = ".bru-cache-" + UUID().uuidString
                defer { _ = unlinkat(root, temporary, 0) }
                try treeWrite(temporary, parent: root, bytes: bytes, mode: 0o444)
                guard renameat(root, temporary, root, index.stored) == 0 else { throw Self.failure() }
            }
            guard fsync(root) == 0 else { throw Self.failure() }
        }
    }
}
