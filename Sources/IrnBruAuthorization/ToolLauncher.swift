import Foundation

// Signing identifiers are only a lookup hint. Both the picker and live ancestry
// verifier must check the returned requirement against the executable itself.
enum ToolLauncher: String {
    case node, python, uv, uvx, bun, deno

    var key: String { "bru-tool:" + rawValue }

    // Checked against nodejs.org 22.15.0 and 26.14.0, python.org 3.13.3,
    // Xcode's Python3.framework, and upstream uv 0.13.12, Bun 1.3.3 and Deno 2.5.6.
    static func signer(identifier: String) -> (tool: Self, requirement: String)? {
        let tool: Self
        let team: String
        switch identifier {
        case "bun": (tool, team) = (.bun, "7FRXF46ZSN")
        case "deno": (tool, team) = (.deno, "2H4KBF436B")
        case "node": (tool, team) = (.node, "HX7739G8FX")
        case "python3", "org.python.python": (tool, team) = (.python, "BMM5U3QVKW")
        case "com.apple.python3": return (.python, #"anchor apple and identifier "com.apple.python3""#)
        case "sh.astral.uv": (tool, team) = (.uv, "2DC432GLL2")
        case "sh.astral.uvx": (tool, team) = (.uvx, "2DC432GLL2")
        default: return nil
        }
        return (tool, #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\#(team)" and identifier "\#(identifier)""#)
    }

    // Caller verifies root protection and enrolls the exact resolved binary.
    static func bottle(at url: URL) -> Self? {
        let parts = url.pathComponents
        guard parts.count >= 8, Array(parts.prefix(4)) == ["/", "opt", "bru", "pkg"] else { return nil }
        let formula = parts[4]
        let binary = parts[parts.count - 1]
        if parts.count == 8, parts[6] == "bin" {
            if formula == "node" || formula.wholeMatch(of: /node@[0-9]+/) != nil, binary == "node" { return .node }
            if formula == binary, binary == "bun" || binary == "deno" { return Self(rawValue: binary) }
            if formula == "uv", binary == "uv" || binary == "uvx" { return Self(rawValue: binary) }
        }
        // Homebrew framework builds resolve bin/python3 to a versioned binary.
        guard let version = formula.wholeMatch(of: /python@(3\.[0-9]+)/)?.1 else { return nil }
        let framework = ["Frameworks", "Python.framework", "Versions", String(version)]
        let tail = Array(parts.dropFirst(6))
        return tail == ["bin", "python" + version] || tail == framework + ["bin", "python" + version]
            || tail == framework + ["Resources", "Python.app", "Contents", "MacOS", "Python"] ? .python : nil
    }
}
