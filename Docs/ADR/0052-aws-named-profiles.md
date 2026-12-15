# 0052: Named AWS profiles

Import long-lived access keys one named profile at a time. IAM Identity Center profiles use a separate [device authorization flow](0056-aws-identity-center.md).

## Discovery and storage

The helper discovers profiles from `~/.aws/config` (`[default]` and `[profile
name]`) and `~/.aws/credentials` (`[name]`). Credential-file access keys take
precedence. Incomplete pairs are rejected instead of combining secrets across
files. Neither source file is changed. The static-key importer reads complete pairs from these files. It never executes a configured credential process.

The UI receives names, types, status, and an import digest, never discovered
secret values. Import selects one profile and binds its exact long-lived key
pair and name to the digest reviewed in the UI. Changed contents require refresh
and review. Manual entry also names a profile. Both paths retain machine
authentication and credential-revision checks before protected Keychain writes.

Each credential has a distinct `AWS_PROFILE_` Keychain account followed by the
uppercase hex encoding of its UTF-8 profile name. Case is significant. The importer reads AWS configuration files directly. It does not import Automic Vault credentials.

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
are never used as a fallback. Standing launcher rules and the default policy belong to the
selected profile. A remembered approval also binds the resolved profile chain.

The Credentials table shows direct profiles, role sources, protected status,
and unsupported configurations. Existing protected names remain discoverable
when plaintext credentials are removed. Custom AWS config paths are supported
at execution; the table discovers the standard `~/.aws` files only.

Reference: https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html
