import CProcessInfo
import Darwin
import Foundation

enum GTKInputCache {
    private static let limit = 64 * 1024

    static func validate(_ data: Data, modules: Set<String>?) throws {
        guard data.count < limit, let text = String(data: data, encoding: .utf8),
              text.unicodeScalars.allSatisfy({ $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }),
              text.hasPrefix("# GTK+ Input Method Modules file\n") else { throw BottlePlan.invalid() }
        let field = #""(?:[^"\\]|\\["n])*""#
        let contexts = try NSRegularExpression(pattern: "^(?:" + field + " ){5}$")
        var seen = Set<String>()
        for block in text.components(separatedBy: "\n\n") {
            let lines = Array(block.split(separator: "\n").drop(while: { $0.hasPrefix("#") }))
            if lines.isEmpty { continue }
            guard lines.count >= 2, let line = lines.first, line.hasPrefix("\"/"), line.hasSuffix("\" "),
                  line.dropFirst(2).dropLast(2).allSatisfy({ !"\"\\:".contains($0) }) else { throw BottlePlan.invalid() }
            let module = String(line.dropFirst().dropLast(2))
            guard module.hasSuffix(".so"), modules?.contains(module) != false, seen.insert(module).inserted else {
                throw BottlePlan.invalid()
            }
            for line in lines.dropFirst() {
                let value = String(line)
                guard value.utf8.count <= 4096,
                      contexts.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else {
                    throw BottlePlan.invalid()
                }
            }
        }
        guard modules == nil || modules == seen else { throw InstallError.message("GTK 3 could not load every selected input module.") }
    }

    static func generate(query: String, directories: [String], modules: Set<String>, uid: uid_t, gid: gid_t) throws -> Data {
        guard (1...128).contains(modules.count),
              ([query] + directories + modules.sorted()).allSatisfy({ !$0.contains(where: { "\"\\:\r\n".contains($0) }) }) else {
            throw BottlePlan.invalid()
        }
        let profile = """
        (version 1)(deny default)(allow sysctl-read)(allow file-read-metadata)
        (allow file-read* file-map-executable (literal "/") (subpath "/System") (subpath "/usr/lib")
            (literal "/usr/bin/env") (subpath "/private/var/db/dyld")
            \(directories.map { "(subpath \"\($0)\")" }.joined(separator: " ")))
        (allow process-exec (literal "/usr/bin/env") (literal "\(query)"))
        """
        let search = "DYLD_LIBRARY_PATH=" + directories.map { $0 + "/lib" }.joined(separator: ":")
        var output = [CChar](repeating: 0, count: limit)
        let count = av_run_index_tool(query, profile, search, modules.sorted().joined(separator: "\n"), uid, gid, &output, Int32(limit))
        guard count >= 0 else { throw InstallError.message("Sandboxed GTK 3 input module query failed (status \(count)).") }
        let data = Data(bytes: output, count: Int(count))
        try validate(data, modules: modules)
        return data
    }
}
