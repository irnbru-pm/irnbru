import CryptoKit
import Foundation
import IrnBruAuthorization

/// ADR 0060. Compare a save to the record actually released to this invocation.
/// Never keep a token in the decision cache or treat a save as proof of use.
struct CredentialRenewal {
    typealias Record = [String: Any]
    let read: ProcessDecisions.Read
    let original: SHA256.Digest
    let deadline: ContinuousClock.Instant

    static func eligible(_ request: CredentialRequest) -> Bool {
        guard request.operation == .use, request.classification != .unknown else { return false }
        let args = request.evidence.arguments
        switch request.tool {
        case .gh:
            return request.key.hasPrefix("GH_TOKEN_REFRESHABLE_") &&
                !args.contains("git-credential") && (!args.contains("auth") || args.starts(with: ["auth", "status"]))
        case .doctl, .cf, .gcloud, .fly, .hog, .railway, .az, .firebase, .vercel:
            // Reviewed commands only. Explicit authentication, including scope
            // edits and bulk operations, must never inherit a refresh decision.
            let excluded: Set<String> = ["login", "logout", "signup", "signin", "signout", "init", "refresh",
                "revoke", "reauth", "switch", "clear", "login:ci", "login:add", "login:use"]
            guard !args.contains(where: excluded.contains) else { return false }
            if args.contains("auth") {
                return args.starts(with: ["auth", "whoami"]) || args.starts(with: ["auth", "status"])
            }
            return true
        case .aws, .supabase, .keyring, .ssh, .gpg: return false
        }
    }

    /// Only fields owned by the audited refresh path may change. The
    /// authenticated client is responsible for the provider exchange.
    static func permits(_ tool: CredentialTool, from old: Data, to new: Data) -> Bool {
        guard !old.isEmpty, !new.isEmpty, old != new else { return false }
        if tool == .fly {
            // Login/signup do not load the original. For ordinary commands the
            // pinned Fly worker only writes here from setAccessTokenIfUnchanged.
            return (try? FlyContext.validateToken(String(decoding: new, as: UTF8.self))) != nil
        }
        guard let before = try? JSONSerialization.jsonObject(with: old) as? Record,
              let after = try? JSONSerialization.jsonObject(with: new) as? Record else { return false }
        switch tool {
        case .gh:
            return pair(before, after, extra: ["expires_at", "expires_in", "refresh_token_expires_at", "refresh_token_expires_in"])
        case .railway:
            return pair(before, after, access: "accessToken", refresh: "refreshToken", extra: ["tokenExpiresAt"])
        case .cf:
            return pair(before, after, access: "oauth_token", extra: ["expiration_time"])
        case .hog:
            return pair(before, after, access: "accessToken", refresh: "refreshToken")
        case .vercel:
            return pair(before, after, access: "token", refresh: "refreshToken", extra: ["expiresAt"])
        case .gcloud:
            return before["type"] as? String == "authorized_user" &&
                token(before, "refresh_token") && token(after, "refresh_token") &&
                same(before, after, except: ["refresh_token", "rapt_token"])
        case .doctl:
            guard let a = before["oauth"] as? Record, let b = after["oauth"] as? Record else { return false }
            return token(before, "access_token") && token(after, "access_token") &&
                token(a, "RefreshToken") && token(b, "RefreshToken") &&
                same(before, after, except: ["access_token", "oauth"]) &&
                same(a, b, except: ["RefreshToken", "ExpiresAt"])
        case .firebase: return firebase(before, after)
        case .az: return azure(before, after)
        default: return false
        }
    }

    private static func token(_ object: Record, _ field: String) -> Bool {
        (object[field] as? String)?.isEmpty == false
    }

    private static func same(_ a: Record, _ b: Record, except fields: Set<String> = []) -> Bool {
        func stable(_ record: Record) -> Data? {
            try? JSONSerialization.data(withJSONObject: record.filter { !fields.contains($0.key) }, options: .sortedKeys)
        }
        guard let original = stable(a) else { return false }
        return original == stable(b)
    }

    private static func pair(_ a: Record, _ b: Record, access: String = "access_token",
                             refresh: String = "refresh_token", extra: Set<String> = []) -> Bool {
        token(a, access) && token(b, access) && token(a, refresh) && token(b, refresh)
            && same(a, b, except: extra.union([access, refresh]))
    }

    private static func firebase(_ a: Record, _ b: Record) -> Bool {
        var changes = 0
        func account(_ x: Record, _ y: Record) -> Bool {
            if same(x, y) { return true }
            guard same(x, y, except: ["tokens"]), let user = x["user"] as? Record, token(user, "email"),
                  let old = x["tokens"] as? Record, let new = y["tokens"] as? Record,
                  pair(old, new, extra: ["expires_at", "expires_in", "id_token"]) else { return false }
            changes += 1
            return true
        }
        guard account(a.filter { $0.key != "additionalAccounts" }, b.filter { $0.key != "additionalAccounts" }) else { return false }
        if a["additionalAccounts"] != nil || b["additionalAccounts"] != nil {
            guard let old = a["additionalAccounts"] as? [Record], let new = b["additionalAccounts"] as? [Record],
                  old.count == new.count, zip(old, new).allSatisfy({ account($0, $1) }) else { return false }
        }
        return changes == 1
    }

    private static func azure(_ a: Record, _ b: Record) -> Bool {
        let buckets: Set<String> = ["AccessToken", "RefreshToken", "IdToken"]
        guard same(a, b, except: buckets) else { return false }
        var owner: String?
        for bucket in buckets where a[bucket] != nil || b[bucket] != nil {
            guard let old = a[bucket] as? [String: Record], let new = b[bucket] as? [String: Record],
                  old.keys == new.keys else { return false }
            for (key, original) in old {
                guard let updated = new[key] else { return false }
                if same(original, updated) { continue }
                guard let id = original["home_account_id"] as? String, !id.isEmpty, owner == nil || id == owner,
                      token(original, "secret"), token(updated, "secret"),
                      same(original, updated, except: ["secret", "cached_at", "expires_on", "extended_expires_on", "refresh_on", "last_modification_time"]) else { return false }
                owner = id
            }
        }
        return owner != nil
    }
}
