import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func gitSSHAccessMatrix() throws {
    for (service, write) in [("git-upload-pack", false), ("git-upload-archive", false), ("git-receive-pack", true)] {
        let operation = try GitSSHOperation.parse(GitSSHOperation.transport + [
            "-o", "SendEnv=GIT_PROTOCOL", "-p", "2222", "git@example.org", service + " '/team/project.git'"
        ])
        #expect(operation.destination == "git@example.org:2222")
        #expect(operation.repository == "/team/project.git")
        #expect(!GitSSHAccess.deny.allows(operation))
        #expect(GitSSHAccess.read.allows(operation) == !write)
        #expect(GitSSHAccess.push.allows(operation))
    }
}

@Test func gitSSHRequiresExactlyOneConstrainedCommand() {
    let valid = ["git@example.org", "git-upload-pack 'team/project.git'"]
    for args in [
        valid, GitSSHOperation.transport + ["-A"] + valid,
        GitSSHOperation.transport + valid + ["extra"],
        GitSSHOperation.transport + ["-p", "0"] + valid,
        GitSSHOperation.transport + ["-M", valid[1]],
        GitSSHOperation.transport + ["example.org", "custom-service 'repo'"],
        GitSSHOperation.transport + ["example.org", "git-upload-pack 'repo' extra"],
    ] {
        #expect(throws: AuthorizationFailure.self) { try GitSSHOperation.parse(args) }
    }
}

@Test func legacyLaunchersStartWithNoGitAccess() throws {
    let prefs = try JSONDecoder().decode(LauncherPreferences.self, from: Data(#"{"name":"Terminal","path":"","helpers":{}}"#.utf8))
    #expect((prefs.gitSSHAccess ?? .deny) == .deny)
}

@Test func globalGitSwitchControlsLegacyRepositoryTransports() throws {
    let process = try ProcessExecution.capture(getpid())
    func evidence(_ args: [String]) -> ExecutionEvidence {
        ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [],
                          launchers: [], arguments: args, workingDirectory: "/")
    }
    let managed = GitSSHOperation.transport + ["git@example.org", "git-upload-pack 'project.git'"]
    #expect(throws: AuthorizationFailure.self) { try GitSSHOperation.capture(evidence(managed), enabled: false) }
    #expect(try GitSSHOperation.capture(evidence(["example.org"]), enabled: false) == nil)
    let old = Data(#"{"version":3,"generation":"00000000-0000-0000-0000-000000000001","enabled":true,"credentials":[]}"#.utf8)
    #expect(try !JSONDecoder().decode(SSHAgentConfiguration.self, from: old).gitSSHEnabled)
}
