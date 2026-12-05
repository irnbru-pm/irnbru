import Foundation
import Security
import Testing
@testable import IrnBruAuthorization

@Test func credentialExposureReportsOnlyCredentialLocations() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    func fixture(_ path: String, _ contents: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    try fixture(".config/gh/hosts.yml", "github.com:\n    user: alice\ninternal.example:\n    user: bob\n")
    try fixture(".azure/msal_token_cache.json", #"{"AccessToken":{"one":{"secret":"example"}}}"#)
    try fixture(".aws/credentials", "[work]\naws_secret_access_key = example\n")
    try fixture(".config/cloudflare/config/work.json", #"{"oauth_token":"example"}"#)
    try fixture(".config/doctl/config.yaml", "auth-contexts:\n  work: example\n")
    try fixture(".config/configstore/firebase-tools.json", #"{"tokens":{"refresh_token":"example"}}"#)
    try fixture(".fly/config.yml", "access_token: example\n")
    try fixture(".config/gcloud/application_default_credentials.json", #"{"refresh_token":"example"}"#)
    try fixture(".railway/config.json", #"{"user":{"accessToken":"@av"},"token":"project metadata"}"#)
    try fixture(".railway/config-dev.json", #"{"user":{"accessToken":"example"}}"#)
    try fixture(".supabase/access-token", "example")
    try fixture(".vercel/auth.json", #"{"token":"example"}"#)
    try fixture(".local/share/python_keyring/keyring_pass.cfg", "[fixture]\naccount = ZXhhbXBsZQ==\n")
    let findings = CredentialExposure.scan(home: home.path, environment: [:]) { service, _ in
        service == "gh:_refreshable:internal.example"
    }

    #expect(Set(findings.map(\.tool)) == Set(CredentialTool.allCases.filter { $0.packageName != nil }))
    #expect(findings.filter { $0.tool == .railway }.map(\.location) == ["~/.railway/config-dev.json"])
    #expect(findings.filter { $0.tool == .gh }.map(\.location) ==
            ["Keychain · gh:_refreshable:internal.example · readable by /usr/bin/security"])
    #expect(findings.allSatisfy { !$0.location.contains("ZXhhbXBsZQ==") })
}

@Test func legacyKeychainExposureUsesTheDecryptACL() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("fixture.keychain").path
    var temporary: SecKeychain?
    let password = Array("fixture".utf8)
    try #require(password.withUnsafeBytes {
        SecKeychainCreate(path, UInt32($0.count), $0.baseAddress, false, nil, &temporary)
    } == errSecSuccess)
    let keychain = try #require(temporary)
    defer { SecKeychainDelete(keychain) }
    var security: SecTrustedApplication?
    try #require(SecTrustedApplicationCreateFromPath("/usr/bin/security", &security) == errSecSuccess)
    let application = try #require(security)
    for (account, trustedApps) in [("public", [application]), ("private", [])] {
        var access: SecAccess?
        try #require(SecAccessCreate("fixture" as CFString, trustedApps as CFArray, &access) == errSecSuccess)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gh:fixture.invalid",
            kSecAttrAccount as String: account, kSecAttrAccess as String: try #require(access),
            kSecUseKeychain as String: keychain, kSecValueData as String: Data("example".utf8)
        ]
        try #require(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
    }
    #expect(CredentialExposure.trustsSecurity("gh:fixture.invalid", keychain: keychain))
    #expect(!CredentialExposure.trustsSecurity("gh:fixture.invalid", account: "private", keychain: keychain))
    #expect(SecKeychainLock(keychain) == errSecSuccess)
    #expect(!CredentialExposure.trustsSecurity("gh:fixture.invalid", keychain: keychain))
}
