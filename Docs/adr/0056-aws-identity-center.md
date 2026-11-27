# 0056: IAM Identity Center through credential_process

Extends ADR 0052. Keep the vendor-signed AWS CLI and existing managed launcher.
Implement SSO in the helper instead of forking the CLI or staging its plaintext
cache. No changes to the isotope builder are needed.

The profile parser resolves named `sso_session` sections and validates the portal,
region, account, role, and scopes before using them. The approved request shows
the SSO authority and retains the complete role chain. Mixed credential providers
fail closed. Missing stored access keys are allowed only for a resolved SSO chain;
all requests still pass through the existing policy, provenance, and approval
transaction checks.

The helper calls RegisterClient, StartDeviceAuthorization, CreateToken, and
GetRoleCredentials over HTTPS with bounded responses and no redirects. It opens
the user’s browser after presenting the verification code. Refresh retains the
client registration and any replacement refresh token. Network/storage failures
surface as errors rather than falling back to another credential source.

Store sessions under `dev.mxcl.irnbru.aws-sso` in the helper-only Keychain access
group. Entries are device-local and available after first unlock, following the
existing VaultStore policy for non-synchronizing services. Hash the session name,
portal, region, and supported scope into the account key. Do not expose SSO tokens
to the app, launcher, vendor executable, logs, or ordinary credential replies.

Serialize session work on the helper’s main actor with one active operation per
session across suspension points. Recheck process identity, cancellation, gate,
machine-authentication policy, and session revision before persistence and release.
Logout advances the session revision before deletion, so suspended refreshes cannot
restore a removed session. Previously issued credentials expire under AWS policy.

SSO role credentials skip GetSessionToken and can feed the existing AssumeRole
chain. The launcher routes explicit SSO login/logout to the helper; other commands
continue to use the generated credential_process configuration. Login/logout use
the same command approval path and accept only the profile selection option.

Tests use an in-memory store, fake clock, and scripted AWS responses to cover
configuration binding, polling, refresh, concurrency, cancellation, logout,
revocation, storage failure, and role chaining. The signed Keychain probe verifies
device-local storage and rejects unentitled readers. A live organization login remains a release
validation step.
