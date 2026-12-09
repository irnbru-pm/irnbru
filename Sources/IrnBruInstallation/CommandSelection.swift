import Darwin
import Foundation

enum CommandFamily: String, CaseIterable, Codable, Sendable {
    case imagemagick, ffmpeg

    var variants: Set<String> { [rawValue, rawValue + "-full"] }
    var paths: [String] {
        switch self {
        case .imagemagick: ["bin/magick"]
        case .ffmpeg: ["bin/ffmpeg", "bin/ffprobe", "bin/ffplay"]
        }
    }
    static let ownersByPath = Dictionary(uniqueKeysWithValues: allCases.flatMap { family in
        family.paths.map { ($0, family) }
    })
    func winner(installed: Set<String>, explicit: Set<String>) -> String? {
        let available = variants.intersection(installed)
        let preferred = available.intersection(explicit)
        let candidates = preferred.isEmpty ? available : preferred
        let full = rawValue + "-full"
        return candidates.contains(full) ? full : candidates.first
    }
    func destinations(_ winner: String) -> [String] {
        paths.map { "/opt/bru/\($0) → /opt/bru/opt/\(winner)/\($0)" }
    }
    func validate(_ manifest: PreparedGeneration) throws {
        let commands = manifest.entries.filter { $0.kind == "file" && $0.executable == true }.map(\.path)
        guard Set(paths).isSubset(of: commands) else { throw BottlePlan.invalid() }
    }
    // The three FFmpeg bin links share one atomically replaced selector.
    var selector: String? { self == .ffmpeg ? ".irnbru-ffmpeg" : nil }
    func targets(_ winner: String?) -> [String: String] {
        guard let winner else { return [:] }
        if let selector {
            var links = Dictionary(uniqueKeysWithValues: paths.map { ($0, "../\(selector)/\($0)") })
            links[selector] = "opt/" + winner
            return links
        }
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, "../opt/\(winner)/\($0)") })
    }
}

struct CommandSelection: Codable, Equatable, Sendable {
    let family: CommandFamily
    let before: [String: String]
    let winner: String?
    static func restoring(_ selections: [Self]?, legacy: LegacyMagickSelection?) throws -> [Self] {
        if let legacy {
            guard selections == nil else { throw BottlePlan.invalid() }
            return [try legacy.selection()]
        }
        return selections ?? []
    }
    var changed: Bool { before != family.targets(winner) }
}

// Activation and removal journals written before FFmpeg support used a single magick link.
struct LegacyMagickSelection: Codable, Sendable {
    let before: String?
    let after: String?
    func selection() throws -> CommandSelection {
        let family = CommandFamily.imagemagick, path = "bin/magick"
        let winner = family.variants.first { family.targets($0)[path] == after }
        guard after == nil || winner != nil else { throw BottlePlan.invalid() }
        return CommandSelection(family: family, before: before.map { [path: $0] } ?? [:], winner: winner)
    }
}

extension InstallationStore {
    func commandSelections(adding: Set<String>, requesting: Set<String>, removing: Set<String> = []) throws -> [CommandSelection] {
        let affected = adding.union(requesting).union(removing)
        return try CommandFamily.allCases.filter { !$0.variants.isDisjoint(with: affected) }.map { family in
            var active = Set<String>(), legacy: [String: String] = [:]
            for name in family.variants {
                guard let link = try publicLink("opt/" + name) else { continue }
                let parts = link.components(separatedBy: "/")
                guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]), PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
                let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
                defer { close(fd) }
                let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                let manifest = try PreparedGeneration.decode(data)
                guard try manifest.descriptor().name == name, try manifest.directory == parts[3] else { throw BottlePlan.invalid() }
                try family.validate(manifest)
                try verifyPreparedGeneration(fd, data: data, manifest: manifest)
                active.insert(name)
                if name == family.rawValue {
                    legacy = Dictionary(uniqueKeysWithValues: family.paths.map { ($0, link + "/" + $0) })
                }
            }
            let explicit = try explicitPackages()
            let current = family.targets(family.winner(installed: active, explicit: explicit))
            var before: [String: String] = [:]
            for path in family.paths + [family.selector].compactMap({ $0 }) {
                before[path] = try publicLink(path)
            }
            guard before == current || before == legacy else {
                throw InstallError.message("Managed command links changed for " + family.rawValue + ".")
            }
            let winner = family.winner(installed: active.union(adding).subtracting(removing), explicit: explicit.union(requesting))
            return CommandSelection(family: family, before: before, winner: winner)
        }
    }

    func publishCommands(_ selections: [CommandSelection]) throws {
        for selection in selections {
            let family = selection.family
            guard selection.winner.map(family.variants.contains) ?? true else { throw BottlePlan.invalid() }
            let after = family.targets(selection.winner)
            let paths = family.paths + [family.selector].compactMap { $0 }
            let migrating = family.selector.map { selection.before[$0] == nil } == true
                && selection.winner != nil && !selection.before.isEmpty
            for path in paths {
                let existing = try publicLink(path)
                let stagedSelector = migrating && path == family.selector && existing == "opt/" + family.rawValue
                guard existing == after[path] || existing == selection.before[path] || stagedSelector else { throw BottlePlan.invalid() }
            }
            // Point the selector at the old build during migration from direct regular links.
            // Once all public paths use it, a single rename switches the whole family.
            if let selector = family.selector, let winner = selection.winner,
               try publicLink(selector) == nil {
                let initial = selection.before.isEmpty ? winner : family.rawValue
                try replacePublicLink(selector, target: "opt/" + initial)
            }
            for path in paths where try publicLink(path) != after[path] {
                try replacePublicLink(path, target: after[path])
            }
        }
    }
}

extension Array where Element == CommandSelection {
    var selectedCommands: [String: String] {
        var commands: [String: String] = [:]
        for selection in self {
            for path in selection.family.paths { commands[path] = selection.winner }
        }
        return commands
    }
}
