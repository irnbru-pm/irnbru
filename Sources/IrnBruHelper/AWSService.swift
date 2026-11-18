import AppKit
import Security
@preconcurrency import XPC
import IrnBruAuthorization
import IrnBruInstallation
import CProcessInfo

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
        let launcher: ExecutionEvidence
        let target: String
        let chain: AWSProfileChain
        let cancellation: RequestCancellation
    }
    private struct Authorization {
        let evidence: ExecutionEvidence
        let base: AWSCredentials
        let revision: UUID
        let machineRevision: UUID?
        let credentialRevision: UUID
        let validateScript: () throws -> Void
        var issued: AWSCredentials?
    }
    private var authorizations: [ProcessExecution: Authorization] = [:]
    let approvals: ToolApprovals
    private var listener: xpc_connection_t?
    private var registrations: [ProcessExecution: Registration] = [:]
    private var verified: Set<String> = []
    init(approvals: ToolApprovals) { self.approvals = approvals }
    func start() throws {
        let listener = xpc_connection_create_mach_service("dev.mxcl.irnbru.aws", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.aws-launcher\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard xpc_connection_set_peer_code_signing_requirement(listener, requirement) == 0 else { throw AuthorizationFailure("Cannot verify AWS Gate Client.") }
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [weak self] event in MainActor.assumeIsolated { self?.accept(event) } }
        xpc_connection_activate(listener)
    }
    func stop() { if let listener { xpc_connection_cancel(listener) }; registrations.removeAll(); authorizations.removeAll(); approvals.cancelAll() }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try AWSPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if xpc_get_type(message) == XPC_TYPE_ERROR {
                        peer.cancellation.cancel(); self.registrations.removeValue(forKey: peer.execution)
                        self.authorizations = self.authorizations.filter { $0.value.evidence.ancestors.first != peer.execution }
                    } else { self.handle(message, peer: peer) }
                }
            }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    private func handle(_ message: xpc_object_t, peer: AWSPeer) {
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
            if !verified.contains(peer.execution.path) {
                try InstallationStore.validateAWSLauncher(peer.execution.path); verified.insert(peer.execution.path)
            }
            let client = try ExecutionEvidence.capture(pid: peer.execution.pid, requiredTarget: peer.execution.path, kind: .awsLauncher)
            switch try string(message, "op", max: 32) {
            case "register":
                authorizations = authorizations.filter { (try? $0.key.validate()) != nil }
                registrations = registrations.filter { (try? $0.key.validate()) != nil }
                guard registrations.count < 128, registrations[peer.execution] == nil, !AWSInvocation.isCredentialRequest(client.arguments) else { throw AuthorizationFailure("AWS registration unavailable.") }
                let target = try string(message, "target", max: 4096)
                guard target == String(peer.execution.path.dropLast("/bin/aws".count)) + "/vendor/aws" else { throw AuthorizationFailure("AWS launcher and vendor generation differ.") }
                if !verified.contains(target) { try InstallationStore.validateAWSExecutable(target); verified.insert(target) }
                let profile = try string(message, "profile", max: 256)
                _ = try AWSInvocation.profile(["--profile", profile], environment: [:])
                var count = 0
                guard let value = xpc_dictionary_get_value(message, "config"), xpc_get_type(value) == XPC_TYPE_DATA,
                      xpc_data_get_length(value) <= 256 * 1024 else { throw AuthorizationFailure("Invalid AWS config snapshot.") }
                let bytes = xpc_dictionary_get_data(message, "config", &count)
                let data = count == 0 ? Data() : Data(bytes: bytes!, count: count)
                guard let text = String(data: data, encoding: .utf8) else { throw AuthorizationFailure("AWS config must be UTF-8.") }
                let chain = try AWSProfileChain.parse(text, selectedProfile: profile, storedProfiles: approvals.storedAWSProfiles())
                guard !chain.region.isEmpty, chain.region.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { throw AuthorizationFailure("Invalid AWS region.") }
                registrations[peer.execution] = Registration(launcher: client, target: target, chain: chain, cancellation: peer.cancellation)
                let section = profile == "default" ? "default" : "profile \(profile)"
                let credentialFlag = AWSInvocation.credentialFlag(irnbru: xpc_dictionary_get_bool(message, "irnbru_credentials"))
                finish(.success("[\(section)]\nregion = \(chain.region)\ncredential_process = \(peer.execution.path) \(credentialFlag)\n"))
            case "credentials":
                guard AWSInvocation.isCredentialRequest(client.arguments), client.ancestors.count >= 2 else { throw AuthorizationFailure("Unbound AWS credential helper.") }
                let target = client.ancestors[0], launcher = client.ancestors[1]
                guard let registration = registrations[launcher], registration.target == target.path else { throw AuthorizationFailure("AWS credential helper is not a child of a registered managed AWS process.") }
                try registration.cancellation.validate()
                try registration.launcher.validate()
                let evidence = try ExecutionEvidence.capture(pid: target.pid, requiredTarget: registration.target, kind: .aws)
                guard evidence.ancestors.first == launcher, evidence.arguments == registration.launcher.arguments else { throw AuthorizationFailure("AWS invocation changed.") }
                if let cached = authorizations[target], cached.evidence == evidence,
                   cached.revision == approvals.currentRevision, cached.machineRevision == approvals.machineRevision?(),
                   try cached.credentialRevision == approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name)) {
                    issue(cached, registration: registration, peer: peer, finish: finish)
                    return
                }
                let script = try BlessingService.shared.context(for: evidence)
                try approvals.submit(operation: .use, key: try AWSProfiles.key(registration.chain.profiles[0].name), evidence: evidence, proposed: nil, cancellation: peer.cancellation, awsChain: registration.chain, notify: {}, finish: { [weak self] result, _ in
                    guard let self else { finish(.failure(AuthorizationFailure("Approval service stopped."))); return }
                    switch result {
                    case .failure(let error): finish(.failure(error))
                    case .success(let value):
                        guard let value, let data = value.data(using: .utf8) else { finish(.failure(AuthorizationFailure("AWS credentials are unavailable."))); return }
                        do {
                            guard let credentialRevision = try self.approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name)) else { throw AuthorizationFailure("AWS credential disappeared.") }
                            let authorization = Authorization(evidence: evidence, base: try JSONDecoder().decode(AWSCredentials.self, from: data),
                                revision: self.approvals.currentRevision, machineRevision: self.approvals.machineRevision?(), credentialRevision: credentialRevision, validateScript: script.validate)
                            self.issue(authorization, registration: registration, peer: peer, finish: finish)
                        } catch { finish(.failure(error)) }
                    }
                })
            default: throw AuthorizationFailure("Unsupported AWS operation.")
            }
        } catch { finish(.failure(error)) }
    }
    private func issue(_ authorization: Authorization, registration: Registration, peer: AWSPeer, finish: @escaping (Result<String, Error>) -> Void) {
        Task { @MainActor in
            do {
                let evidence = authorization.evidence
                let validate = {
                    try authorization.validateScript()
                    try peer.cancellation.validate(); try peer.execution.validate()
                    try registration.cancellation.validate(); try registration.launcher.validate()
                    try self.approvals.validateAWSRelease(evidence: evidence, chain: registration.chain)
                    guard self.approvals.machineRevision?() == authorization.machineRevision,
                          self.approvals.currentRevision == authorization.revision,
                          try self.approvals.credentialRevision(try AWSProfiles.key(registration.chain.profiles[0].name)) == authorization.credentialRevision else { throw AuthorizationFailure("AWS authority changed during issuance.") }
                }
                try validate()
                let credentials: AWSCredentials
                if let issued = authorization.issued, issued.expiration.map({ $0.timeIntervalSinceNow > 300 }) ?? true {
                    credentials = issued
                } else {
                    credentials = try await AWSCredentialIssuer.resolve(authorization.base, chain: registration.chain, arguments: evidence.arguments, processID: evidence.target.pid, validate: validate, mfa: self.mfa, sts: { try await self.sts(region: $0, parameters: $1, credentials: $2) })
                }
                try validate()
                guard authorizations.count < 128 || authorizations[evidence.target] != nil else { throw AuthorizationFailure("AWS invocation limit reached.") }
                var saved = authorization; saved.issued = credentials
                authorizations[evidence.target] = saved
                finish(.success(String(decoding: try credentials.credentialProcessJSON(), as: UTF8.self)))
            } catch { finish(.failure(error)) }
        }
    }
    private func mfa(_ serial: String) throws -> String {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any], session[kCGSessionOnConsoleKey as String] as? Bool == true, session["CGSSessionScreenIsLocked"] as? Bool != true else { throw AuthorizationFailure("AWS MFA requires an active user session.") }
        let alert = NSAlert(); alert.messageText = "AWS MFA required"; alert.informativeText = "Enter the current code for \(serial)."
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24)); field.setAccessibilityLabel("AWS MFA code"); alert.accessoryView = field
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
