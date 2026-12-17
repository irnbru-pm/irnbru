import Foundation
import IrnBruAuthorization

/// A request-local selection. Only public labels and slot numbers leave the helper.
@MainActor final class GPGSigningReview {
    struct Key: Equatable {
        let slot: Int
        let revision: UUID
        let fingerprint: String
        var account: String { GPGConfiguration.account(slot) }
    }

    private(set) var selected: Key
    private(set) var choices: [GPGKeyChoice] = []
    private let keys: [Key]
    private let initial: Key
    private let configuration: GPGConfiguration
    private let fixed: Bool
    private let usesDefault: Bool

    init(configuration: GPGConfiguration, initial: Key, available: [Key], requested: String?, usesDefault: Bool) throws {
        guard configuration.containsKey(initial.slot), requested == nil || requested == initial.fingerprint else {
            throw AuthorizationFailure("The requested signing key changed.")
        }
        self.configuration = configuration
        self.initial = initial
        self.selected = initial
        self.fixed = requested != nil
        self.usesDefault = usesDefault
        keys = requested == nil ? available.filter { configuration.containsKey($0.slot) } : []
        if keys.count > 1, keys.contains(initial) {
            choices = keys.map { GPGKeyChoice(slot: $0.slot, label: label($0), fingerprint: $0.fingerprint) }
        }
    }

    private func label(_ key: Key) -> String {
        let name = configuration.displayName(for: key.slot)
        let suffix = key.fingerprint.suffix(12)
        let collision = keys.contains { $0.slot != key.slot && $0.fingerprint.hasSuffix(suffix) }
        let fingerprint = collision ? key.fingerprint + " · #\(key.slot)" : String(suffix)
        let hint = fixed ? " (requested by Git)" : (usesDefault && key == initial ? " (default)" : "")
        return "\(name) · \(fingerprint)" + hint
    }

    var name: String { label(selected) }

    func select(_ slot: Int, request: CredentialRequest, revision: (String) throws -> UUID?) throws -> CredentialRequest {
        guard !fixed, choices.count > 1, let key = keys.first(where: { $0.slot == slot }),
              request.tool == .gpg, request.key == selected.account, request.credentialRevision == selected.revision,
              try GPGConfiguration.requestedFingerprint(request.evidence.arguments) == nil,
              try revision(selected.account) == selected.revision, try revision(key.account) == key.revision else {
            throw AuthorizationFailure("Signing keys changed. Retry signing for a fresh review.")
        }
        let next = try CredentialRequest(operation: .use, key: key.account, credentialRevision: key.revision,
            evidence: request.evidence, tool: .gpg, sshContext: request.context)
        selected = key
        return next
    }
}
