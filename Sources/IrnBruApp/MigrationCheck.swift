import Foundation
import IrnBruInstallation

enum MigrationCheck {
    static func storeName(_ name: String) -> String {
        SandboxedFormula.storeName(for: name) ?? name
    }

    // The worker reports roots from its approved dependency graph. Use them only
    // to offer editing the current selection; the user still chooses what to drop.
    static func preparationFailures(_ message: String, requested: ArraySlice<String>) -> [String: String]? {
        let lines = message.split(separator: "\n", maxSplits: 1)
        let prefix = "Affected packages: "
        guard lines.count == 2, lines[0].hasPrefix(prefix) else { return nil }
        let names = Set(lines[0].dropFirst(prefix.count).components(separatedBy: ", "))
        let affected = Set(requested.filter { names.contains(storeName($0)) })
        guard !names.isEmpty, Set(affected.map(storeName)) == names else { return nil }
        return Dictionary(uniqueKeysWithValues: affected.map { ($0, String(lines[1])) })
    }
}
