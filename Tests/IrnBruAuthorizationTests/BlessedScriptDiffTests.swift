import Foundation
import Testing
import IrnBruAuthorization

@Test func blessedScriptDiffShowsReviewedAndCurrentLines() {
    let rows = blessedScriptDiff(
        previous: Data("one\ntwo\nthree\n".utf8),
        current: Data("one\nchanged\nthree\nfour\n".utf8)
    )

    #expect(rows == [
        "--- Blessed",
        "+++ Current",
        "@@ -1,4 +1,5 @@",
        "  one",
        "- two",
        "+ changed",
        "  three",
        "+ four",
        "  ",
    ])
}

@Test func blessedScriptDiffLimitsUnchangedContext() {
    let previous = (1...20).map { "line \($0)" }.joined(separator: "\n")
    let current = previous.replacingOccurrences(of: "line 10", with: "changed 10")

    let rows = blessedScriptDiff(previous: Data(previous.utf8), current: Data(current.utf8))

    #expect(rows == [
        "--- Blessed",
        "+++ Current",
        "@@ -7,7 +7,7 @@",
        "  line 7",
        "  line 8",
        "  line 9",
        "- line 10",
        "+ changed 10",
        "  line 11",
        "  line 12",
        "  line 13",
    ])
}

@Test func largeDiffRetainsEveryRemovedAndAddedLine() throws {
    let old = (0..<501).map { "old \($0)" }
    let new = (0..<501).map { "new \($0)" }
    let rows = try #require(blessedScriptDiff(previous: Data(old.joined(separator: "\n").utf8), current: Data(new.joined(separator: "\n").utf8)))
    #expect(rows.filter { $0.hasPrefix("- ") }.count == old.count)
    #expect(rows.filter { $0.hasPrefix("+ ") }.count == new.count)
    #expect(rows.contains("- old 500"))
    #expect(rows.contains("+ new 500"))
}
