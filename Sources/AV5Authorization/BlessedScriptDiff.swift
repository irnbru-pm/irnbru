import Foundation

// Ported from AV4; the context and hunk format are shared with its review UI.
public func blessedScriptDiff(previous: Data, current: Data) -> [String]? {
    guard let previous = String(data: previous, encoding: .utf8),
          let current = String(data: current, encoding: .utf8)
    else { return nil }
    if previous == current { return ["--- Blessed", "+++ Current"] }
    let old = previous.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let new = current.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    // Keep adversarial large replacements linear rather than blocking the approval UI.
    guard old.count * new.count <= 250_000 else {
        return ["--- Blessed", "+++ Current", "@@ Full replacement (large diff) @@"]
            + old.map { "- " + $0 } + new.map { "+ " + $0 }
    }
    let changes = new.difference(from: old)
    let removals = Dictionary(uniqueKeysWithValues: changes.removals.map { change in
        if case .remove(let offset, let line, _) = change { return (offset, line) }
        preconditionFailure("Expected a removal")
    })
    let insertions = Dictionary(uniqueKeysWithValues: changes.insertions.map { change in
        if case .insert(let offset, let line, _) = change { return (offset, line) }
        preconditionFailure("Expected an insertion")
    })
    var rows: [(text: String, oldLine: Int?, newLine: Int?)] = []
    var oldIndex = 0
    var newIndex = 0
    while oldIndex < old.count || newIndex < new.count {
        if let removed = removals[oldIndex] {
            rows.append(("- \(removed)", oldIndex + 1, nil))
            oldIndex += 1
        } else if let inserted = insertions[newIndex] {
            rows.append(("+ \(inserted)", nil, newIndex + 1))
            newIndex += 1
        } else if oldIndex < old.count, newIndex < new.count {
            rows.append(("  \(old[oldIndex])", oldIndex + 1, newIndex + 1))
            oldIndex += 1
            newIndex += 1
        } else {
            break
        }
    }

    let context = 3
    let changed = rows.indices.filter { rows[$0].oldLine == nil || rows[$0].newLine == nil }
    var hunks: [Range<Int>] = []
    for index in changed {
        let range = max(rows.startIndex, index - context)..<min(rows.endIndex, index + context + 1)
        if let last = hunks.last, range.lowerBound <= last.upperBound {
            hunks[hunks.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else {
            hunks.append(range)
        }
    }

    var output = ["--- Blessed", "+++ Current"]
    for hunk in hunks {
        let oldLines = hunk.compactMap { rows[$0].oldLine }
        let newLines = hunk.compactMap { rows[$0].newLine }
        output.append("@@ -\(diffRange(oldLines)) +\(diffRange(newLines)) @@")
        output.append(contentsOf: hunk.map { rows[$0].text })
    }
    return output
}

private func diffRange(_ lines: [Int]) -> String {
    guard let first = lines.first else { return "0,0" }
    return lines.count == 1 ? "\(first)" : "\(first),\(lines.count)"
}

