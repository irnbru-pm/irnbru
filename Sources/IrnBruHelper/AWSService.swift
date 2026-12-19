import AppKit
import Security
@preconcurrency import XPC
import IrnBruAuthorization
import IrnBruInstallation
import CProcessInfo

// The accessory app has no Edit menu to route Command-V to a modal field editor.
private final class AWSCodeField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v",
           let editor = currentEditor(), window?.firstResponder === editor {
            editor.paste(self)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class AWSPeer: @unchecked Sendable {
    let connection: xpc_connection_t
    let execution: ProcessExecution
    let cancellation = RequestCancellation()
    init(_ connection: xpc_connection_t) throws {
        self.connection = connection
        execution = try ProcessExecution.capture(xpc_connection_get_pid(connection))
        guard execution.uid == getuid(), xpc_connection_get_euid(connection) == getuid() else { throw AuthorizationFailure("Wrong AWS user session.") }
    }
}
@MainActor final class AWSService {
    private struct Registration {
        let seals: RequestSeals
        let launcher: ExecutionEvidence
        let target: String
        let chain: AWSProfileChain
        let cancellation: RequestCancellation
    }
    private struct Authorization {
        let evidence: ExecutionEvidence
        let base: AWSCredentials?
        let revision: UUID
        let machineRevision: UUID?
        let credentialRevision: UUID?
        let ssoRevision: UUID
        let script: BlessingService.Context
        var issued: AWSCredentials?
    }
    private var authorizations: [ProcessExecution: Authorization] = [:]
    let approvals: ToolApprovals
    private var listener: xpc_connection_t?
    private var registrations: [ProcessExecution: Registration] = [:]
    private let sso: AWSSSOProvider = {
        let store = VaultStore.CredentialService.awsSSO.store
        return AWSSSOProvider(read: { try store.read($0) }, write: { key, data in
            if let data { try store.write(data, account: key) } else { try store.delete(key) }
        }, openBrowser: { url, code in
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true,
                  session["CGSSessionScreenIsLocked"] as? Bool != true else { throw AuthorizationFailure("SSO sign-in requires an active user session.") }
            let alert = NSAlert(); alert.messageText = "Sign in to AWS IAM Identity Center"
            alert.informativeText = "Continue in your browser and confirm the code \(code). Only approve this sign-in if the code matches."
            alert.addButton(withTitle: "Open Browser"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw AuthorizationFailure("SSO sign-in canceled.") }
            guard NSWorkspace.shared.open(url) else { throw AuthorizationFailure("Could not open the SSO sign-in page.") }
        })
    }()
    init(approvals: ToolApprovals) { self.approvals = approvals }
    func start() throws {
        let listener = xpc_connection_create_mach_service("dev.mxcl.irnbru.aws", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.aws-launcher\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard xpc_connection_set_peer_code_signing_requirement(listener, requirement) == 0 else { throw AuthorizationFailure("Cannot verify AWS Gate Client.") }
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [weak self] event in MainActor.assumeIsolated { self?.accept(event) } }
        xpc_connection_activate(listener)
    }
    func stop() { if let listener { xpc_connection_cancel(listener) }; listener = nil; registrations.removeAll(); authorizations.removeAll(); approvals.cancelAll() }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try AWSPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if xpc_get_type(message) == XPC_TYPE_ERROR {
                        self.approvals.disconnected(peer.cancellation)
                        if self.registrations[peer.execution]?.cancellation === peer.cancellation {
                            self.registrations.removeValue(forKey: peer.execution)
                            self.authorizations = self.authorizations.filter { $0.value.evidence.ancestors.first != peer.execution }
                        }
                    } else {
                        Task { @MainActor in await self.handle(message, peer: peer) }
                    }
                }
            }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    @concurrent private static func inspect(_ execution: ProcessExecution, seals: RequestSeals) async throws -> ExecutionEvidence.Verification {
        try InstallationStore.validateAWSLauncher(execution.path)
        return try ExecutionEvidence.captureVerified(peer: execution, kind: .awsLauncher, seals: seals)
    }

    private func handle(_ message: xpc_object_t, peer: AWSPeer) async {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let response = xpc_dictionary_create_reply(message) else { return }
        let finish: (Result<String, Error>) -> Void = { result in
            switch result {
            case .success(let value): xpc_dictionary_set_bool(response, "ok", true); xpc_dictionary_set_string(response, "value", value)
            case .failure(let error): xpc_dictionary_set_bool(response, "ok", false); xpc_dictionary_set_string(response, "error", error.localizedDescription)
            }
            xpc_connection_send_message(peer.connection, response)
        }
        do {
            guard av_xpc_message_matches_execution(message, peer.execution.pid, peer.execution.version, peer.execution.uid, peer.execution.session) else { throw AuthorizationFailure("AWS requester changed.") }
            try peer.execution.validate()
            try peer.cancellation.validate()
            let operation = try string(message, "op", max: 32)
            let seals: RequestSeals
            switch operation {
            case "register", "console-session":
                seals = RequestSeals()
            case "credentials":
                // The credential subprocess has a new connection. Find the existing
                // invocation before inspecting its ancestry, then rebind below.
                let ancestors = try ExecutionEvidence.originalAncestors(of: peer.execution)
                guard ancestors.count >= 2, let registration = registrations[ancestors[1]] else {
                    throw AuthorizationFailure("Unbound AWS credential helper.")
                }
                seals = registration.seals
            default: throw AuthorizationFailure("Unsupported AWS operation.")
            }
            let verifiedClient = try await Self.inspect(peer.execution, seals: seals)
            try peer.cancellation.validate()
            guard listener != nil else { throw AuthorizationFailure("AWS service stopped.") }
            let client = verifiedClient.evidence
            try verifiedClient.validateCurrent(client)
            switch operation {
            case "register", "console-session":
                authorizations = authorizations.filter { (try? $0.key.validate()) != nil }
                registrations = registrations.filter { (try? $0.key.validate()) != nil }
                guard registrations.count < 128, registrations[peer.execution] == nil, !AWSInvocation.isCredentialRequest(client.arguments) else { throw AuthorizationFailure("AWS registration unavailable.") }
                let target = try string(message, "target", max: 4096)
                guard target == String(peer.execution.path.dropLast("/bin/aws".count)) + "/vendor/aws" else { throw AuthorizationFailure("AWS launcher and vendor generation differ.") }
                try InstallationStore.validateAWSExecutable(target)
                let profile = try string(message, "profile", max: 256)
                _ = try AWSInvocation.profile(["--profile", profile], environment: [:])
                var count = 0
                guard let value = xpc_dictionary_get_value(message, "config"), xpc_get_type(value) == XPC_TYPE_DATA,
                      xpc_data_get_length(value) <= 256 * 1024 else { throw AuthorizationFailure("Invalid AWS config snapshot.") }
                let bytes = xpc_dictionary_get_data(message, "config", &count)
                let data = count == 0 ? Data() : Data(bytes: bytes!, count: count)
                guard let text = String(data: data, encoding: .utf8) else { throw AuthorizationFailure("AWS config must be UTF-8.") }
                let action = try AWSInvocation.consoleAction(client.arguments)
                var consoleProfiles = try approvals.consoleLogin.profiles()
                guard (operation == "console-session") == (action != nil) else { throw AuthorizationFailure("Update the managed AWS CLI launcher in IrnBru to use console login.") }
                if let action {
                    if action.name == "login" { consoleProfiles.insert(profile) }
                    else if !consoleProfiles.contains(profile) { throw AuthorizationFailure("No managed console session for this profile.") }
                }
                let chain = try AWSProfileChain.parse(text, selectedProfile: profile, storedProfiles: approvals.storedAWSProfiles(), consoleProfiles: consoleProfiles)
                guard !chain.region.isEmpty, chain.region.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { throw AuthorizationFailure("Invalid AWS region.") }
                registrations[peer.execution] = Registration(seals: seals, launcher: client, target: target, chain: chain, cancellation: peer.cancellation)
                if action != nil {
                    try await authorize(verifiedClient, registration: registrations[peer.execution]!, peer: peer, finish: finish)
                    return
                }
                if try AWSInvocation.ssoAction(client.arguments) != nil {
                    guard chain.sso != nil else { throw AuthorizationFailure("Select an IAM Identity Center profile with --profile.") }
                    try await authorize(verifiedClient, registration: registrations[peer.execution]!, peer: peer, finish: finish)
                    return
                }
                let section = profile == "default" ? "default" : "profile \(profile)"
                let credentialFlag = AWSInvocation.credentialFlag(irnbru: xpc_dictionary_get_bool(message, "irnbru_credentials"))
                finish(.success("[\(section)]\nregion = \(chain.region)\ncredential_process = \(peer.execution.path) \(credentialFlag)\n"))
            case "credentials":
                guard AWSInvocation.isCredentialRequest(client.arguments), client.ancestors.count >= 2 else { throw AuthorizationFailure("Unbound AWS credential helper.") }
                let target = client.ancestors[0], launcher = client.ancestors[1]
                guard let registration = registrations[launcher], registration.seals === seals, registration.target == target.path else { throw AuthorizationFailure("AWS credential helper is not a child of a registered managed AWS process.") }
                try registration.cancellation.validate()
                async let launcherCheck = registration.launcher.verify(seals: registration.seals)
                async let targetCheck = ExecutionEvidence.inspect(target, requiredTarget: registration.target, kind: .aws, seals: seals)
                let (verifiedLauncher, verifiedTarget) = try await (launcherCheck, targetCheck)
                try peer.cancellation.validate()
                try registration.cancellation.validate()
                guard registrations[launcher]?.cancellation === registration.cancellation else { throw AuthorizationFailure("AWS registration ended.") }
                try verifiedClient.validateCurrent(client)
                try verifiedLauncher.validateCurrent(registration.launcher)
                let evidence = verifiedTarget.evidence
                try verifiedTarget.validateCurrent(evidence)
                guard evidence.ancestors.first == launcher, evidence.arguments == registration.launcher.arguments else { throw AuthorizationFailure("AWS invocation changed.") }
                if let cached = authorizations[target], cached.script.seals === seals, cached.evidence == evidence,
                   cached.ssoRevision == sso.revision, cached.revision == approvals.policy(for: CredentialTool.aws.gateID(profile: registration.chain.selected.name)).revision, cached.machineRevision == approvals.machineRevision?(),
                   try cached.credentialRevision == approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name)) {
                    issue(cached, registration: registration, peer: peer, finish: finish)
                    return
                }
                try await authorize(verifiedTarget, registration: registration, peer: peer, finish: finish)
            default: throw AuthorizationFailure("Unsupported AWS operation.")
            }
        } catch { finish(.failure(error)) }
    }
    private func authorize(_ verification: ExecutionEvidence.Verification, registration: Registration, peer: AWSPeer, finish: @escaping (Result<String, Error>) -> Void) async throws {
        let evidence = verification.evidence
        let enrollment = ToolApprovals.IntermediaryEnrollment()
        let prepared = try await approvals.prepareRequest(verification)
        let script = prepared.script
        try registration.cancellation.validate()
        try approvals.submit(operation: .use, key: try AWSProfiles.key(registration.chain.profiles[0].name), prepared: prepared, proposed: nil, cancellation: peer.cancellation, enrollment: enrollment, awsChain: registration.chain, validateContext: { try registration.cancellation.validate() }, notify: {}, finish: { [weak self] result, _ in
            guard let self else { finish(.failure(AuthorizationFailure("Approval service stopped."))); return }
            switch result {
            case .failure(let error): finish(.failure(error))
            case .success(let value):
                do {
                    let credentialRevision = try self.approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name))
                    let base: AWSCredentials?
                    if registration.chain.sso != nil || registration.chain.consoleLogin { base = nil }
                    else {
                        guard let value, credentialRevision != nil else { throw AuthorizationFailure("AWS credential disappeared.") }
                        base = try JSONDecoder().decode(AWSCredentials.self, from: Data(value.utf8))
                    }
                    let authorization = Authorization(evidence: evidence, base: base,
                        revision: self.approvals.policy(for: CredentialTool.aws.gateID(profile: registration.chain.selected.name)).revision, machineRevision: self.approvals.machineRevision?(), credentialRevision: credentialRevision, ssoRevision: self.sso.revision, script: script)
                    self.issue(authorization, registration: registration, peer: peer) { result in
                        finish(result.flatMap { value in Result { try enrollment.save?(); return value } })
                    }
                } catch { finish(.failure(error)) }
            }
        })
    }
    private func issue(_ authorization: Authorization, registration: Registration, peer: AWSPeer, finish: @escaping (Result<String, Error>) -> Void) {
        Task { @MainActor in
            do {
                let evidence = authorization.evidence
                let whileWaiting: @MainActor () throws -> Void = {
                    try peer.cancellation.validate()
                    try registration.cancellation.validate()
                    try peer.execution.validate()
                    try authorization.script.validatePending()
                }
                let validate: @MainActor () async throws -> Void = {
                    try whileWaiting()
                    async let launcher = registration.launcher.verify(seals: registration.seals)
                    async let request = evidence.verify(seals: registration.seals)
                    let controllers = try await authorization.script.verifyControllers()
                    let (verifiedLauncher, verifiedRequest) = try await (launcher, request)
                    // No suspension between the live checks and the authorization decision.
                    try authorization.script.validate(using: controllers)
                    try peer.cancellation.validate(); try peer.execution.validate()
                    try registration.cancellation.validate(); try verifiedLauncher.validateCurrent(registration.launcher)
                    try self.approvals.validateAWSRelease(evidence: evidence, verification: verifiedRequest, chain: registration.chain)
                    guard self.sso.revision == authorization.ssoRevision, self.approvals.machineRevision?() == authorization.machineRevision,
                          self.approvals.policy(for: CredentialTool.aws.gateID(profile: registration.chain.selected.name)).revision == authorization.revision,
                          try self.approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name)) == authorization.credentialRevision else { throw AuthorizationFailure("AWS authority changed during issuance.") }
                }
                try await validate()
                let source = registration.chain.profiles[0]
                if let action = try AWSInvocation.consoleAction(evidence.arguments) {
                    guard registration.chain.consoleLogin, source == registration.chain.selected, evidence.kind == .awsLauncher,
                          try !approvals.storedAWSProfiles().contains(source.name) else { throw AuthorizationFailure("AWS profile changed. Retry the command.") }
                    if action.name == "logout" {
                        try approvals.consoleLogin.logout(source.name)
                        finish(.success("Signed out of AWS profile ‘\(source.name)’."))
                    } else {
                        let identity = try await approvals.consoleLogin.login(name: source.name, region: action.region ?? registration.chain.region,
                            expectedIdentity: source.loginIdentity, validate: validate, verify: { try self.verifyConsoleLogin($0, profile: source.name) })
                        finish(.success("Signed in as \(identity) for profile ‘\(source.name)’."))
                    }
                    return
                }
                let action = try AWSInvocation.ssoAction(evidence.arguments)
                if action == "logout", let profile = registration.chain.sso {
                    try sso.logout(profile); authorizations.removeAll()
                    finish(.success("Signed out of IrnBru SSO session ‘\(profile.sessionName)’. Previously issued AWS credentials expire normally."))
                    return
                }
                let credentials: AWSCredentials
                if let issued = authorization.issued, issued.expiration.map({ $0.timeIntervalSinceNow > 300 }) ?? true {
                    credentials = issued
                } else {
                    let base: AWSCredentials
                    if let profile = registration.chain.sso { base = try await sso.credentials(profile, forceLogin: action == "login", whileWaiting: whileWaiting, validate: validate) }
                    else if registration.chain.consoleLogin {
                        base = try await approvals.consoleLogin.credentials(source.name, expectedIdentity: source.loginIdentity,
                            verify: { try self.verifyConsoleLogin($0, profile: source.name) }, whileWaiting: whileWaiting, validate: validate)
                    }
                    else if let stored = authorization.base { base = stored }
                    else { throw AuthorizationFailure("Missing AWS credentials.") }
                    credentials = try await AWSCredentialIssuer.resolve(base, chain: registration.chain, arguments: evidence.arguments, processID: evidence.target.pid, validate: validate, mfa: self.mfa, sts: { try await self.sts(region: $0, parameters: $1, credentials: $2) })
                }
                try await validate()
                if action == "login" {
                    finish(.success("Signed in to IAM Identity Center with IrnBru."))
                    return
                }
                guard authorizations.count < 128 || authorizations[evidence.target] != nil else { throw AuthorizationFailure("AWS invocation limit reached.") }
                var saved = authorization; saved.issued = credentials
                authorizations[evidence.target] = saved
                finish(.success(String(decoding: try credentials.credentialProcessJSON(), as: UTF8.self)))
            } catch { finish(.failure(error)) }
        }
    }
    private func verifyConsoleLogin(_ url: URL, profile: String) throws -> String {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { throw AuthorizationFailure("AWS sign-in requires an active user session.") }
        guard NSWorkspace.shared.open(url) else { throw AuthorizationFailure("Could not open AWS Sign-In.") }
        let alert = NSAlert()
        alert.messageText = "Sign in to AWS profile ‘\(profile)’"
        alert.informativeText = "Complete sign-in in your browser, then paste the verification code from AWS."
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        let field = AWSCodeField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.setAccessibilityLabel("AWS verification code")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { throw AuthorizationFailure("AWS sign-in canceled.") }
        return field.stringValue
    }
    private func mfa(_ serial: String) throws -> String {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true, session["CGSSessionScreenIsLocked"] as? Bool != true else { throw AuthorizationFailure("AWS MFA requires an active user session.") }
        let alert = NSAlert(); alert.messageText = "AWS MFA required"; alert.informativeText = "Enter the current code for \(serial)."
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        let field = AWSCodeField(frame: NSRect(x: 0, y: 0, width: 280, height: 24)); field.setAccessibilityLabel("AWS MFA code"); alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { throw AuthorizationFailure("AWS MFA canceled.") }
        let code = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...8).contains(code.count), code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw AuthorizationFailure("MFA code must contain 6 to 8 digits.") }
        return code
    }
    private func sts(region: String, parameters: [String: String], credentials: AWSCredentials) async throws -> AWSCredentials {
        let signed = try awsSTSRequest(region: region, parameters: parameters, credentials: credentials)
        var request = URLRequest(url: signed.url); request.httpMethod = "POST"; request.httpBody = signed.body; request.timeoutInterval = 30
        signed.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let session = URLSession(configuration: .ephemeral, delegate: NoSTSRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        for try await byte in stream {
            guard data.count < 1024 * 1024 else { throw AWSCredentialError.invalidResponse("response exceeds 1 MiB") }; data.append(byte)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw AWSCredentialError.invalidResponse("STS rejected credential issuance") }
        return try parseAWSTSCredentials(data)
    }
    private func string(_ message: xpc_object_t, _ key: String, max: Int) throws -> String {
        guard let value = xpc_dictionary_get_value(message, key), xpc_get_type(value) == XPC_TYPE_STRING, xpc_string_get_length(value) <= max, let text = xpc_string_get_string_ptr(value) else { throw AuthorizationFailure("Invalid AWS field: \(key).") }
        return String(cString: text)
    }
}
private final class NoSTSRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
