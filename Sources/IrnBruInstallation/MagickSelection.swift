import Darwin
import Foundation

struct MagickSelection: Codable, Equatable, Sendable {
    static let variants: Set<String> = ["imagemagick", "imagemagick-full"]
    static let path = "bin/magick"
    let before: String?
    let after: String?

    static func winner(installed: Set<String>, explicit: Set<String>) -> String? {
        let available = variants.intersection(installed)
        let preferred = available.intersection(explicit)
        let candidates = preferred.isEmpty ? available : preferred
        return candidates.contains("imagemagick-full") ? "imagemagick-full" : candidates.first
    }

    static func target(_ name: String) -> String { "../opt/" + name + "/bin/magick" }
    var changed: Bool { before != after }
    var destination: String? {
        after.map { "/opt/bru/bin/magick → /opt/bru/" + $0.dropFirst(3) }
    }
}

extension InstallationStore {
    func magickSelection(adding: Set<String>, requesting: Set<String>, removing: Set<String> = []) throws -> MagickSelection? {
        guard !MagickSelection.variants.isDisjoint(with: adding.union(requesting).union(removing)) else { return nil }
        var active = Set<String>()
        var legacy: String?
        for name in MagickSelection.variants {
            guard let link = try publicLink("opt/" + name) else { continue }
            let parts = link.components(separatedBy: "/")
            guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]), PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
            let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
            defer { close(fd) }
            let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: 8 * 1024 * 1024)
            let manifest = try PreparedGeneration.decode(data)
            guard try manifest.descriptor().name == name, try manifest.directory == parts[3], manifest.containsMagick else { throw BottlePlan.invalid() }
            try verifyPreparedGeneration(fd, data: data, manifest: manifest)
            active.insert(name)
            if name == "imagemagick" { legacy = link + "/bin/magick" }
        }
        let explicit = try explicitPackages()
        let before = try publicLink(MagickSelection.path)
        let current = MagickSelection.winner(installed: active, explicit: explicit).map(MagickSelection.target)
        // Older installations linked regular directly and published no command for full alone.
        guard before == current || (legacy != nil && before == legacy) || (before == nil && legacy == nil) else {
            throw InstallError.message("Managed link changed: /opt/bru/bin/magick.")
        }
        let winner = MagickSelection.winner(installed: active.union(adding).subtracting(removing), explicit: explicit.union(requesting))
        return MagickSelection(before: before, after: winner.map(MagickSelection.target))
    }

    func publishMagick(_ selection: MagickSelection?) throws {
        guard let selection else { return }
        if let target = selection.after {
            guard MagickSelection.variants.contains(where: { MagickSelection.target($0) == target }) else { throw BottlePlan.invalid() }
        }
        let existing = try publicLink(MagickSelection.path)
        if existing == selection.after { return }
        guard existing == selection.before else { throw BottlePlan.invalid() }
        try replacePublicLink(MagickSelection.path, target: selection.after)
    }
}

extension PreparedGeneration {
    var containsMagick: Bool {
        entries.contains { $0.path == MagickSelection.path && $0.kind == "file" && $0.executable == true }
    }
}
