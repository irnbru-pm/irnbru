# Stage five validation

November 5, 2026. See ADR 0017 for the managed AWS boundary.

The reviewed AWS CLI 2.39.3 package passed installer-signature, timestamp,
notarization, package-version and native-component checks. Its manifest contains
7,567 files. A signed staged AV5 app installed the full distribution and signed
AV launcher under `/opt/av/av5`; existing AV4 and other AWS installations were not
modified. The update view reports the reviewed version as installed.

Live results:

- `/opt/av/av5/bin/aws --version` reports AWS CLI 2.39.3, Python 3.14.8 and arm64.
- Calling `--av5-credentials` directly fails parent binding.
- A copied, still-signed launcher outside the protected installation is rejected.
- A normal AWS invocation reaches the gate and fails when no credential exists.
- A synthetic default key pair produced an elevated IAM approval with the exact
  command, managed Target and original launch chain. Deny stopped the vendor CLI
  at credential retrieval. The endpoint was loopback and no AWS request was made.
- A launcher-only integration update was offered and installed without replacing
  the vendor generation; the UI returned to up to date and `aws --version` passed.
- The live privileged endpoint rejects substituted AWS artifact identity and a
  stale expected installation. The AWS launcher cannot read the private Keychain
  directly, even when signed with our Developer ID identity.
- The synthetic Keychain item was removed afterward; deletion refuses to remove
  any non-fixture value. Existing Touch ID and GitHub policy were preserved.

`swift test` covers the ported AWS read allowlist, profile parsing, signing and
response parsing; invocation selection and elevated classification; temporary
issuance, MFA/role chaining, and authority revocation across asynchronous issuance.
The separate `AV5_AWS_PAYLOAD="$PWD/Build/catalog/aws" swift test` run exercises
vendor-signed native publication plus resource substitution and writable-resource
rejection. Generic installer and authorization regression suites also pass.

Not yet validated against a real AWS account: STS success, real role permissions,
and an actual MFA challenge. The UI provides explicit Add / Replace AWS
Credentials; it does not read or migrate existing plaintext or AV4 credentials.
A user can validate the normal flow with `aws sts get-caller-identity` after adding
an AV5 key pair, then try a role profile and an elevated IAM read. Policy permits
recognized reads for eligible Verified Launchers; elevated use requires Full
Access or Approval.

Candidates remain the signed app's reviewed catalog. No newer AWS release was
activated during this stage. No removal, garbage collection, SSO, arbitrary
credential providers or Homebrew migration was introduced.
