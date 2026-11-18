import Foundation
import Testing
@testable import IrnBruApp
import IrnBruAuthorization

@MainActor @Test func importsOnlyDefaultAWSConfigWithoutChangingFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config")
    let text = "[default]\naws_access_key_id=AKIAEXAMPLE\naws_secret_access_key=example\n[profile other]\naws_access_key_id=OTHER\naws_secret_access_key=other\n"
    try Data(text.utf8).write(to: file)
    let result = try AWSProfiles.load(directory: directory.path).credential("default")
    #expect(result.accessKeyID == "AKIAEXAMPLE")
    #expect(result.secretAccessKey == "example")
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    let link = directory.appendingPathComponent("link")
    try FileManager.default.moveItem(at: file, to: link)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: link)
    #expect(throws: AWSCredentialError.self) { try AWSProfiles.load(directory: directory.path) }
    try FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: link, to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
    #expect(throws: AWSCredentialError.self) { try AWSProfiles.load(directory: directory.path) }
}

@Test func rejectsAmbiguousAndTemporaryAWSImports() throws {
    for config in [
        "[profile other]\naws_access_key_id=key\naws_secret_access_key=secret",
        "[default]\naws_access_key_id=key",
        "[default]\naws_access_key_id=ASIAEXAMPLE\naws_secret_access_key=secret",
        "[default]\naws_access_key_id=key\naws_secret_access_key=secret\naws_session_token=token",
        "[default]\naws_access_key_id=key\naws_access_key_id=other\naws_secret_access_key=secret",
        "[default]\ncredential_process=do-not-run"
    ] {
        #expect(throws: AWSCredentialError.self) { try AWSProfiles(config: config, credentials: "").credential("default") }
    }
    let ordinary = try AWSProfileChain.parse("[default]\nregion=us-west-2", selectedProfile: "default")
    let plaintext = try AWSProfileChain.parse("[default]\nregion=us-west-2\naws_access_key_id=ignored\naws_secret_access_key=ignored\naws_session_token=ignored", selectedProfile: "default")
    #expect(ordinary == plaintext)
    #expect(throws: AWSCredentialError.self) {
        try AWSProfileChain.parse("[default]\ncredential_process=do-not-run\naws_access_key_id=ignored", selectedProfile: "default")
    }
}
