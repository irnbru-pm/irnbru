import Foundation
import IrnBruInstallation

enum MigrationCheck {
    static func storeName(_ name: String) -> String {
        SandboxedFormula.storeName(for: name) ?? name
    }

    // Keep worker backtraces and unrelated failures out of the completion summary.
    static func reason(for name: String, failure: String?) -> String {
        guard let failure else { return "Installation did not complete." }
        let store = storeName(name)
        let prefix = "Skipped " + store + " — "
        let lines = failure.components(separatedBy: "\n")
        var reason = lines.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) } ?? lines[0]
        if reason.hasPrefix(store + ": ") { reason.removeFirst(store.count + 2) }
        if reason.contains("sandboxed formula failed"), reason.contains("SIGKILL") {
            return "The build was interrupted. You can retry this package."
        }
        if reason.contains("expected an installed executable") { return "The build requires a command the sandbox doesn’t support." }
        return String(reason.prefix(240))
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
