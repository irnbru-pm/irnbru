import Foundation
import Testing
@testable import IrnBruApp

@Test func bundledCatalogWorksWithoutCacheAndSurvivesCorruptCache() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = directory.appending(path: "catalog.json")
    let bundled = try PackageCatalog.local(cacheURL: cache)
    #expect(bundled.needsRefresh)
    #expect(bundled.packages.first { $0.name == "awscli" }?.executables?.contains("aws") == true)
    #expect(bundled.packages.count > 8000)
    #expect(bundled.packages.contains { $0.name == "jq" && $0.desc != nil && $0.homepage != nil })
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for contents in ["not json", "[]", #"[{"name":"../bad"}]"#] {
        try Data(contents.utf8).write(to: cache)
        let fallback = try PackageCatalog.local(cacheURL: cache)
        #expect(fallback.packages.count == bundled.packages.count)
        #expect(fallback.needsRefresh)
    }
}

@Test func updatedCatalogIsAbbreviatedPersistentAndExpiresAfterADay() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = directory.appending(path: "catalog.json")
    let full = Data(#"[{"name":"jq","desc":"JSON processor","homepage":"https://jqlang.org","executables":["jq"],"bottle":{"files":{}}},{"name":"../bad"}]"#.utf8)
    let packages = try PackageCatalog.decode(full)
    #expect(packages.map(\.name) == ["jq"])
    try PackageCatalog.save(packages, to: cache)
    let stored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [[String: Any]])
    #expect(Set(stored[0].keys) == ["name", "desc", "homepage", "executables"])
    let now = Date()
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: cache.path)
    let fresh = try PackageCatalog.local(cacheURL: cache, now: now)
    #expect(fresh.packages.map(\.name) == ["jq"])
    #expect(!fresh.needsRefresh)
    #expect(fresh.packages.first?.executables == ["jq"])
    let stale = try PackageCatalog.local(cacheURL: cache, now: now.addingTimeInterval(86401))
    #expect(stale.needsRefresh)
    #expect(stale.packages.map(\.name) == ["jq"])
    #expect(throws: (any Error).self) { try PackageCatalog.save([], to: cache) }
    #expect(try PackageCatalog.local(cacheURL: cache).packages.map(\.name) == ["jq"])
}

@Test func missingExecutableMetadataIsAllowed() throws {
    let packages = try PackageCatalog.decode(Data(#"[{"name":"example"}]"#.utf8))
    #expect(packages.first?.executables == nil)
}

@Test func binaryCaskSearchMetadataIncludesDeclaredCommands() throws {
    let data = Data(#"""
        [{"token":"example-cli","artifacts":[{"binary":["tools/run"],"target":"$HOMEBREW_PREFIX/bin/example"},{"zap":[]}]},
         {"token":"with-hook","artifacts":[{"binary":["bin/run"]},{"postflight":null}]},
         {"token":"desktop","artifacts":[{"app":["Desktop.app"]}]}]
        """#.utf8)
    let packages = try PackageCatalog.binaryCasks(data)
    #expect(packages.map(\.name) == ["example-cli"])
    #expect(packages.first?.executables == ["example"])
    #expect(packages.first?.isCask == true)
}
