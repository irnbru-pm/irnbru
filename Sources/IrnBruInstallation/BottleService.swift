import Foundation

public struct BottleService: Codable, Sendable, Equatable {
    public let arguments: [String]
    public let keep_alive: Bool
    public let prefix_workdir: Bool
    public let unsupported: String?

    var valid: Bool {
        if let unsupported { return unsupported.utf8.count <= 80 && arguments.isEmpty }
        guard let program = arguments.first, arguments.count <= 64 else { return false }
        let parts = program.components(separatedBy: "/")
        return parts.count == 2 && ["bin", "sbin"].contains(parts[0]) && PreparedGeneration.component(parts[1])
            && arguments.allSatisfy { $0.utf8.count <= 2048 && !$0.contains("$") && $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }
}
