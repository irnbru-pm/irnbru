import Foundation

enum MigrationCheck {
    // The worker reports roots from its approved dependency graph. Use them only
    // to offer editing the current selection; the user still chooses what to drop.
    static func preparationFailures(_ message: String, requested: ArraySlice<String>) -> [String: String]? {
        let lines = message.split(separator: "\n", maxSplits: 1)
        let prefix = "Affected packages: "
        guard lines.count == 2, lines[0].hasPrefix(prefix) else { return nil }
        let names = Set(lines[0].dropFirst(prefix.count).components(separatedBy: ", "))
        guard !names.isEmpty, names.isSubset(of: requested) else { return nil }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, String(lines[1])) })
    }
}
