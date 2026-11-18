# 0052: Named AWS profiles

Supersedes the default-only import in ADR 0051. No migration or compatibility
path is provided for prior app versions or Automic Vault.

## Discovery and storage

The helper discovers profiles from `~/.aws/config` (`[default]` and `[profile
name]`) and `~/.aws/credentials` (`[name]`). Credential-file access keys take
precedence. Incomplete pairs are rejected instead of combining secrets across
files. Neither source file is changed. SSO/browser login, credential processes,
web identity, and other unsupported providers are listed but cannot be imported.

The UI receives names, types, status, and an import digest, never discovered
secret values. Import selects one profile and binds its exact long-lived key
pair and name to the digest reviewed in the UI. Changed contents require refresh
and review. Manual entry also names a profile. Both paths retain machine
authentication and credential-revision checks before protected Keychain writes.

Each credential has a distinct `AWS_PROFILE_` Keychain account followed by the
uppercase hex encoding of its UTF-8 profile name. Case is significant. No old
single-credential account is read, migrated, or deleted. AV4 import code is removed.

## Runtime authority

The selected profile comes from existing `--profile` / `AWS_PROFILE` resolution.
Config-defined role chains may end at any protected source profile, not just
`default`. A named profile missing from both config and protected storage fails;
there is no default fallback. Missing role sources, cycles, excessive depth,
and unsupported providers fail closed. MFA, region, and role ARN handling remain.

Each credential-use request binds the selected profile, full resolved role chain,
and source profile's Keychain account. Authorization caching and final release
revalidate that account's revision. Vendor AWS CLI still receives only the
helper-generated config and the approved credentials; ambient plaintext keys
are never used as a fallback. Policy gates remain tool-wide, including temporary
grants; this change does not introduce per-profile policy restrictions.

The Credentials table shows direct profiles, role sources, protected status,
and unsupported configurations. Existing protected names remain discoverable
when plaintext credentials are removed. Custom AWS config paths are supported
at execution as before; the table discovers the standard `~/.aws` files only.

Reference: https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html
