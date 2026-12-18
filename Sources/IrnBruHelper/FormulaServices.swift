import Foundation
import IrnBruCore
import IrnBruInstallation

// Only the per-user helper talks to launchd. All callers share this actor.
actor FormulaServices {
    static let shared = FormulaServices()
    private let prefix = "dev.mxcl.irnbru.formula."
    private let domain = "gui/\(getuid())"
    private let home: URL
    private let executable: String
    init(home: URL = .homeDirectory, executable: String = "/opt/bru/bin/bru") {
        self.home = home
        self.executable = executable
    }
    private let files = FileManager.default
    private var pending = Set<String>()

    struct Package: Decodable, Equatable, Sendable {
        let name: String
        let path: String
        let service: String?
        let serviceGeneration: String?
        func definition() throws -> BottleService? {
            try service.map { try JSONDecoder().decode(BottleService.self, from: Data($0.utf8)) }
        }
    }

    static func packages(_ data: Data) throws -> [Package] {
        struct Inventory: Decodable { let packages: [Package] }
        return try JSONDecoder().decode(Inventory.self, from: data).packages
    }

    func reserve(_ name: String) throws {
        guard BottlePlan.validName(name), pending.insert(name).inserted else {
            throw InstallError.message("Invalid service name or another operation is in progress.")
        }
    }

    func release(_ name: String) { pending.remove(name) }

    private func directory(login: Bool) -> URL {
        home.appending(path: login ? "Library/LaunchAgents" : "Library/Application Support/dev.mxcl.irnbru/Services")
    }

    private func file(_ name: String, login: Bool) -> URL {
        directory(login: login).appending(path: prefix + name + ".plist")
    }

    private func launchctl(_ args: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = args
        process.standardOutput = output; process.standardError = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: bytes, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            if args[0] == "bootstrap" {
                // launchctl suggests running as root, which targets the wrong service domain.
                let detail = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                throw InstallError.message("launchctl bootstrap failed (\(process.terminationStatus)). \(detail) Check Login Items in System Settings and retry as your login user.")
            }
            throw InstallError.message("launchctl \(args[0]) failed (\(process.terminationStatus)). \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }

    struct Job { let pid: Int?; let exit: Int? }

    private func jobs() throws -> [String: Job] {
        var jobs = [String: Job]()
        for line in try launchctl(["list"]).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, fields[2].hasPrefix(prefix) else { continue }
            let name = String(fields[2].dropFirst(prefix.count))
            if BottlePlan.validName(name) { jobs[name] = Job(pid: Int(fields[0]), exit: Int(fields[1])) }
        }
        return jobs
    }

    // Claim only regular plists belonging to this user and naming this exact job.
    private func registeredGeneration(_ url: URL, name: String) throws -> String? {
        var stat = Darwin.stat()
        if lstat(url.path, &stat) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(.EIO)
        }
        guard stat.st_uid == getuid(), stat.st_mode & S_IFMT == S_IFREG, stat.st_size <= 64 * 1024,
              let dict = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any],
              dict["Label"] as? String == prefix + name,
              let args = dict["ProgramArguments"] as? [String], args.count == 5,
              args.prefix(3).elementsEqual([executable, "--service-exec", name]) else {
            throw InstallError.message("Unrecognized service file at \(url.path).")
        }
        return args[4]
    }

    func rows(_ packages: [Package]) throws -> [FormulaServiceRow] {
        let jobs = try jobs()
        var names = Set(jobs.keys)
        let paths = Dictionary(uniqueKeysWithValues: packages.map { ($0.name, $0.path) })
        let definitions = Dictionary(uniqueKeysWithValues: try packages.compactMap { p in
            try p.definition().map { (p.name, $0) }
        })
        names.formUnion(definitions.compactMap { $0.value.unsupported == nil ? $0.key : nil })
        let login = directory(login: true)
        if files.fileExists(atPath: login.path) {
            for url in try files.contentsOfDirectory(at: login, includingPropertiesForKeys: nil)
                where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "plist" {
                let name = String(url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
                if BottlePlan.validName(name) { names.insert(name) }
            }
        }
        let generations = Dictionary(uniqueKeysWithValues: packages.compactMap { p in p.serviceGeneration.map { (p.name, $0) } })
        return names.sorted().map { name in
            let spec = definitions[name], job = jobs[name]
            do {
                let login = try registeredGeneration(file(name, login: true), name: name)
                let session = try registeredGeneration(file(name, login: false), name: name)
                let pinned = login ?? session
                let issue: String?
                if spec == nil { issue = "Installed service definition unavailable." }
                else if let unsupported = spec?.unsupported { issue = "Unsupported service field: " + unsupported }
                else if let pinned, pinned != generations[name] { issue = "The service definition has changed. Restart to use the installed version." }
                else { issue = nil }
                var row = FormulaServiceRow(name: name, registered: login != nil, loaded: job != nil, pid: job?.pid,
                    exitCode: job?.exit, eligible: spec != nil && spec?.unsupported == nil, issue: issue)
                if let spec, let program = spec.arguments.first, let path = paths[name] {
                    row.arguments = [path + "/" + program] + spec.arguments.dropFirst()
                    row.workingDirectory = spec.prefix_workdir ? "/opt/bru" : nil
                }
                return row
            } catch {
                return FormulaServiceRow(name: name, registered: false, loaded: job != nil, pid: job?.pid,
                    exitCode: job?.exit, eligible: false, issue: error.localizedDescription)
            }
        }
    }

    func change(_ action: FormulaServiceAction, name: String, package: Package?) async throws {
        let login = file(name, login: true), session = file(name, login: false)
        let loginGeneration = try registeredGeneration(login, name: name)
        let sessionGeneration = try registeredGeneration(session, name: name)
        let registered = loginGeneration != nil, temporary = sessionGeneration != nil
        let job = try jobs()[name]
        guard job == nil || registered || temporary else { throw InstallError.message("Cannot verify ownership of the loaded service.") }
        if action == .stop {
            guard registered || temporary || job != nil || package?.service != nil else {
                throw InstallError.message("No installed or registered service for " + name + ".")
            }
            if let job { try await unload(name, job) }
            if registered { try files.removeItem(at: login) }
            if temporary { try files.removeItem(at: session) }
            return
        }
        guard let package, let generation = package.serviceGeneration, let spec = try package.definition() else {
            throw InstallError.message("No installed service definition for \(name).")
        }
        if let field = spec.unsupported { throw InstallError.message("Unsupported service field for \(name): \(field).") }
        if action != .restart, let pinned = loginGeneration ?? sessionGeneration, pinned != generation {
            throw InstallError.message("The service definition has changed. Restart " + name + " to use the installed version.")
        }
        let persistent = action != .run || registered
        if job != nil && action != .restart && (!persistent || registered) { return }
        let url = persistent ? login : session
        let plist: [String: Any] = [
            "Label": prefix + name, "RunAtLoad": true, "KeepAlive": spec.keep_alive,
            "ProgramArguments": [executable, "--service-exec", name, URL(filePath: package.path).lastPathComponent, generation],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if action == .restart, let job { try await unload(name, job) }
        try data.write(to: url, options: .atomic)
        // A running temporary job can gain a login file without spawning a second PID.
        if job == nil || action == .restart {
            do { _ = try launchctl(["bootstrap", domain, url.path]) }
            catch {
                if !(persistent ? registered : temporary), try jobs()[name] == nil {
                    try files.removeItem(at: url)
                }
                throw error
            }
        }
        if persistent && temporary { try files.removeItem(at: session) }
    }

    private func unload(_ name: String, _ job: Job) async throws {
        _ = try launchctl(["bootout", domain + "/" + prefix + name])
        let deadline = ContinuousClock.now + .seconds(60)
        while try jobs()[name] != nil || job.pid.map({ kill(pid_t($0), 0) == 0 }) == true {
            guard ContinuousClock.now < deadline else { throw InstallError.message("Timed out waiting for \(name) to stop.") }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
