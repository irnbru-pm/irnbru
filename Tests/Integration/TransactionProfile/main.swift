import Foundation

// Single-threaded standalone benchmark. Counters are injected into temporary copies only.
enum Profile {
    nonisolated(unsafe) static var bytes = 0, scans = 0, journal = Data()
    nonisolated(unsafe) static var start = DispatchTime.now(), phase = "", label = "", rows = [String]()
    static func begin(_ next: String) {
        let now = DispatchTime.now()
        if !phase.isEmpty {
            rows.append("\(label),\(phase),\(now.uptimeNanoseconds - start.uptimeNanoseconds),\(scans),\(bytes)")
        }
        phase = next
        start = now
        scans = 0
        bytes = 0
    }
}

func run(_ count: Int) throws {
    let fm = FileManager.default
    let directory = realpath(fm.temporaryDirectory.path, nil)!
    defer { free(directory) }
    let root = URL(fileURLWithPath: String(cString: directory)).appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("source"), base = root.appendingPathComponent("store")
    func openStore() throws -> InstallationStore {
        try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    }
    let store = try openStore()
    let names = (0..<count).map { "client\($0)" }, requested = names.joined(separator: "\n")
    let deps = (0..<(count == 2 ? 1 : 4)).map { "shared\($0)" }
    var manifests = [String: Data](), packages = [[String: Any]]()
    func stage(_ name: String, version: Int, dependencies: [String]) throws {
        let bin = source.appendingPathComponent("pkg/\(name)/\(version)/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let content = Data(repeating: UInt8(version), count: dependencies.isEmpty ? 32 << 20 : 256 << 10)
        try content.write(to: bin.appendingPathComponent(name))
        let hash = TreeManifest.hash(content)
        var spec: [String: Any] = ["name": name, "version": String(version), "bottle_tag": "arm64_tahoe",
            "bottle_url": "https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:" + hash,
            "bottle_digest": hash, "metadata_digest": hash, "keg_only": false, "dependencies": dependencies,
            "notices": [String]()]
        packages.append(spec)
        spec.removeValue(forKey: "notices")
        spec["dependencies"] = dependencies.map { ["name": $0] }
        spec["recipe"] = "full-bottle-v7"
        spec["preparation_digest"] = hash
        let identity = try JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys])
        manifests[name] = try JSONSerialization.data(withJSONObject: [
            "format": 1, "identity": String(decoding: identity, as: UTF8.self),
            "entries": [["path": "bin", "kind": "directory"], ["path": "bin/" + name, "kind": "file",
                         "size": content.count, "digest": hash, "executable": true]]], options: [.sortedKeys])
    }
    for name in deps { try stage(name, version: 1, dependencies: []) }
    let seed = try BottlePlan(requested: deps.joined(separator: "\n"), manifests: deps.map { manifests[$0]! })
    _ = try store.publishBottle(seed, source: source, expectedState: store.bottleState(for: seed)) { true }
    try fm.removeItem(at: source)
    Profile.begin("")
    Profile.rows.removeAll()
    let shared = packages
    for version in 1...2 {
        let upgrade = version == 2
        packages = shared
        for name in names { try stage(name, version: version, dependencies: deps) }
        let resolution = try JSONSerialization.data(withJSONObject: packages)
        let job = UUID(), connection = UUID()
        Profile.label = "\(count),\(upgrade ? "upgrade" : "install")"
        Profile.begin("review")
        if !upgrade {
            guard try store.missingBottles(names, keepingInstalledListed: false) == names else { fatalError() }
        }
        let inventory = try store.bottleInventory(forApproval: true)
        let resolved = try ResolvedBottlePlan(data: resolution)
        guard try store.bottleInventory(forApproval: true) == inventory else { fatalError() }
        func preflight() throws {
            try store.preflightBottles(resolved.packageNames, requireInstalled: upgrade ? Set(names) : [])
        }
        let initial = try resolved.initialReview(requested: requested, upgrading: upgrade, batch: true,
            job: job, inventory: inventory, preflight: preflight)
        var approval = BottleApproval(review: initial, connection: connection)
        try approval.consume(job: job.uuidString, digest: initial.digest, connection: connection, connected: true)
        guard try TreeManifest.hash(store.bottleInventory(forApproval: true)) == initial.state else { fatalError() }
        try preflight()
        guard try TreeManifest.hash(store.bottleInventory(forApproval: true)) == initial.state else { fatalError() }
        let (plan, review) = try resolved.preparedReview(requested: requested, upgrading: upgrade, batch: true,
            manifests: manifests, skipped: [:], hooks: []) { try store.bottleReview($0, job: job) }
        precondition(!review.current)
        _ = try store.publishBottle(plan, source: source, expectedState: review.state, batch: true) { true }
        Profile.begin("")
        func validate(_ store: InstallationStore) throws {
            for (path, target) in plan.links {
                guard try store.publicLink(path) == target else { fatalError("Wrong link: " + path) }
            }
            guard try store.explicitPackages() == Set(names + deps),
                  !fm.fileExists(atPath: base.appendingPathComponent(".bottle-activation.json").path) else { fatalError() }
        }
        try validate(store)
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: Profile.journal, mode: 0o400)
        Profile.begin("recovery")
        let reopened = try openStore()
        try reopened.locked {}
        Profile.begin("")
        let installed = try reopened.installedBottles()
        precondition(installed.packages.count == count + deps.count && installed.dependencies == Set(deps))
        for name in names + deps {
            let path = base.appendingPathComponent("bin/" + name)
            let bytes = try Data(contentsOf: path)
            precondition(bytes == Data(repeating: deps.contains(name) ? 1 : UInt8(version),
                                       count: deps.contains(name) ? 32 << 20 : 256 << 10))
        }
        try validate(reopened)
    }
    for row in Profile.rows { print(row) }
}

print("roots,operation,phase,ns,inventory_scans,hashed_bytes")
for count in [2, 25] { try run(count) }
