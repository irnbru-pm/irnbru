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

@Test func gcloudRequestsUseTheSharedGateAndPreserveAccountBinding() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "launcher", requirement: "launcher", runtime: .hardened, name: "Launcher")
    let context = try JSONDecoder().decode(GcloudContext.self, from: Data(#"{"account":"a@b","universe":"googleapis.com","project":"alpha"}"#.utf8))
    let key = "GCLOUD_AUTH_614062"
    func request(_ arguments: [String], _ operation: CredentialOperation = .use, key: String = "GCLOUD_AUTH_614062") throws -> CredentialRequest {
        let evidence = ExecutionEvidence(kind: .gcloud, target: process, targetCodeHash: Data([1]), ancestors: [], launchers: [launcher], arguments: arguments, workingDirectory: "/")
        return try CredentialRequest(operation: operation, key: key, credentialRevision: nil, evidence: evidence,
            proposedValue: operation == .save ? "fixture" : nil, tool: .gcloud, gcloudContext: context)
    }
    let read = try request(["projects", "list"])
    #expect(GcloudContext.account(forKey: key) == context.account)
    #expect(read.context.contains("Project: alpha"))
    #expect(GateConfiguration(defaultAccess: .readOnly).decision(for: read) == .allow)
    #expect(try GateConfiguration(defaultAccess: .readOnly).decision(for: request(["projects", "list", "--flags-file=custom"])) == .approvalRequired)
    #expect(try GateConfiguration(defaultAccess: .fullExceptSecretDumps).decision(for: request(["auth", "revoke"])) == .allow)
    for op in [CredentialOperation.save, .delete] {
        #expect(try GateConfiguration(defaultAccess: .fullIncludingSecretDumps).decision(for: request(["auth", "login"], op)) == .approvalRequired)
    }
    #expect(GateConfiguration(defaultDenial: .noAccess).decision(for: read) == .deny)
    #expect(throws: (any Error).self) { try request(["projects", "list"], key: "GCLOUD_AUTH_62") }
    #expect(GatePolicyRegions.levels(for: .gcloud) == GatePolicyRegions.levels(for: .aws))
}
