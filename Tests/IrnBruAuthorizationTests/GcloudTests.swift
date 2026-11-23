import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func gcloudCredentialSelectionBindsAccountAndUniverse() throws {
    let key = "GCLOUD_AUTH_614062"
    func context(_ account: String, _ universe: String) throws -> GcloudContext {
        try JSONDecoder().decode(GcloudContext.self, from: JSONEncoder().encode(["account": account, "universe": universe]))
    }
    try context("a@b", "googleapis.com").validate(key: key)
    #expect(throws: (any Error).self) { try context("A@b", "googleapis.com").validate(key: key) }
    #expect(throws: (any Error).self) { try context("a@b", "other.example").validate(key: key) }
}

@Test func gcloudStoreAdmitsOnlyUserOAuth() throws {
    var value = ["type": "authorized_user", "universe_domain": "googleapis.com",
                 "token_uri": "https://oauth2.googleapis.com/token", "revoke_uri": "https://oauth2.googleapis.com/revoke",
                 "refresh_token": "fixture", "client_id": "client", "client_secret": "fixture"]
    func validate() throws {
        try GcloudContext.validateCredential(String(decoding: JSONEncoder().encode(value), as: UTF8.self))
    }
    try validate()
    value["access_token"] = "fixture"
    #expect(throws: (any Error).self) { try validate() }
    value.removeValue(forKey: "access_token")
    value["token_uri"] = "https://example.com/token"
    #expect(throws: (any Error).self) { try validate() }
}
