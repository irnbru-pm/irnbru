import Foundation
import Testing
@testable import AV5App
import AV5Authorization

@MainActor @Test func importsOnlyDefaultAWSConfigWithoutChangingFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("config")
    let text = "[default]\naws_access_key_id=AKIAEXAMPLE\naws_secret_access_key=example\n[profile other]\naws_access_key_id=OTHER\naws_secret_access_key=other\n"
    try Data(text.utf8).write(to: file)
    let result = try JSONDecoder().decode(AWSCredentials.self, from: AWSCredentialView.configCredential(path: file.path))
    #expect(result.accessKeyID == "AKIAEXAMPLE")
    #expect(result.secretAccessKey == "example")
    #expect(try String(contentsOf: file, encoding: .utf8) == text)
    let link = directory.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(throws: AWSCredentialError.self) { try AWSCredentialView.configCredential(path: link.path) }
    try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
    #expect(throws: AWSCredentialError.self) { try AWSCredentialView.configCredential(path: file.path) }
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
        #expect(throws: AWSCredentialError.self) { try AWSProfileChain.importDefaultCredentials(config) }
    }
    let ordinary = try AWSProfileChain.parse("[default]\nregion=us-west-2", selectedProfile: "default")
    let plaintext = try AWSProfileChain.parse("[default]\nregion=us-west-2\naws_access_key_id=ignored\naws_secret_access_key=ignored\naws_session_token=ignored", selectedProfile: "default")
    #expect(ordinary == plaintext)
    #expect(throws: AWSCredentialError.self) {
        try AWSProfileChain.parse("[default]\ncredential_process=do-not-run\naws_access_key_id=ignored", selectedProfile: "default")
    }
}
