# IrnBru

IrnBru is Homebrew rebuilt for agents.

- **Agents MUST NOT modify your stack**
  - Root owned installs gated by your fingerprint.
  - Unified, consistent install control for `npm`, `uv` and beyond.
- **Agents MUST NOT read your credentials**
  - We forked and patched all credential bearing packages (eg. `gh`, `aws`,
    etc.)
  - Now they store their secrets in the macOS keychain.
- **Agents MUST obtain human approval**
  - Application of secrets is almost as important as the secret itself.
  - All sensitive usage of secrets imposes an IrnBru Approval Gate secured with
    your fingerprint.
  - Fully configurable per severity level and per app or CLI.

> [!IMPORTANT]
> We bring modern macOS security primitives to the command line: codesigning &,
> strict identity verification, TCC, sandboxes, XPC, biometrics, etc. *Everything
> that counts.*

> [!TIP]
> Manage and approve actions across all your Macs or even from your iPhone.

> From the creator of Homebrew.

&nbsp;


## Execution Control

- Approve package installs across ecosystems from `bru` to `npm` to `uv`.
- Configure automatic approval per app or agent harness
- Allow or denial approvals for specific apps for short durations
- Approve across Macs or from your iPhone

## Secret Storage & Exfiltration

Command line tools are stuck in the past often storing
secrets in plaintext that any agent or malware can read. We patch vulnerable
tools to store their secrets in the macOS keychain and federate access based on
usage.

> [!WARNING]
>
> `gh` stores its bearer token securely in the keychain… right?
> 
> Bzzzzz! Incorrect. Anything on your computer can get your token with this:
>
> ```sh
> /usr/bin/security find-generic-password -s 'gh:github.com' -w
> ```
>
> IrnBru patches `gh` to use the keychain *properly*.

> [!NOTE]
>
> Even after securing the token properly agents and malware can just type:
> `gh auth token`. This is *secret exfiltration* and IrnBru patches `gh` (and
> other tools like it) so secrets cannot be released without human approval.

## Applied Secret Usage

> The secrets manager should know what the secrets *do*

We categorize use of secrets in applicable tools so you can configure sensible
defaults that prevent agents and malware deleting prod without a human in the
loop.

This happens at the *packaging layer* so it requires no plugins or
configuration. IrnBru brings just-works to approval policy for *all* tools.

> [!NOTE]
> We go all out. Our AWS credential provider exchanges access keys for short-lived
> STS credentials, supports MFA and chained roles, and separately gates commands
> that may need your original access keys as **Elevated Secret Application**.

## Irn Scripts

Add some YAML front matter to a script to:

- Approve specific tool executions
- Read named secrets from Settings → Secrets
- Automatically install packages in a suitable sandbox
- Configure macOS sandbox restrictions

Running the script shows an approval gate or you can automatically approve usage
for specific apps or agent harnesses.

> [!TIP]
> ### Irn Scripts Should
> - Give agents well defined, temporary escalations for tool use.
> - Make scripts for humans that help you keep your Terminal authorization gates at low-sensitivity.
> ### Irn Scripts Should **NOT**
> - Propagate sensitive policies to other Verified Launchers; *instead define authorization gates*.

&nbsp;


## Get started

> Requires Apple Silicon and macOS 27+.

[Build and install IrnBru](docs/development.md#irnbru-installation), then
[set up the CLI](docs/development.md#command-line-installation).

```sh
bru install jq gh
bru upgrade jq
bru list
```

## Documentation

- [Package compatibility and troubleshooting](docs/package-compatibility.md)
- [Filesystem layout](docs/adr/0033-unified-package-store.md) · [Configuration examples](docs/adr/0034-keg-local-supplied-examples.md)
- [Irn Scripts](docs/irn-scripts.md)
- [Isotopes](Isotopes/README.md) · [Release maintenance](docs/isotope-builder.md)
- [Development](docs/development.md) · [Current plan](docs/irnbru-integration-plan.md) · [Architecture decisions](docs/adr/)

Shared security model: [domain language][domain], [architecture][architecture]
and [positioning][positioning].

[domain]: https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md
[architecture]: https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md
[positioning]: https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md

## Tool integrations

GitHub CLI and AWS CLI download when you install them. The app contains reviewed
version pins and our AWS launcher; downloaded packages are verified and cached
for retries. First installation requires internet access.

### `aws`

**Today:** We ship the vendor-signed AWS CLI with a small signed launcher, not an
AWS CLI fork. Our credential provider keeps access keys in protected Keychain
custody per named profile, supplies short-lived STS credentials, and supports MFA
and chained roles. The Credentials table discovers profiles in `~/.aws/config`
and `~/.aws/credentials`; import copies selected access keys without modifying
those files. Use `aws --profile work` or `AWS_PROFILE=work`. Role profiles use
their protected source profile; missing profiles never fall back to `default`.
IAM Identity Center profiles with `sso_session` use browser sign-in and automatic
refresh through IrnBru. SSO tokens stay in the helper’s device-local Keychain;
AWS CLI receives temporary role credentials through `credential_process`.

```sh
aws sso login --profile work   # optional: the first approved command signs in
aws sts get-caller-identity --profile work
aws sso logout --profile work # removes this session from IrnBru
```

Use an existing modern SSO profile in `~/.aws/config`; see the
[configuration example](docs/aws-sso.md). Logout affects every profile sharing
that IrnBru session. Already-issued credentials remain valid until AWS expires
them. Legacy inline SSO profiles and external credential providers remain
unsupported.
Verified Launcher policies distinguish reads, writes, and credential disclosure;
commands that need the original access keys require **Elevated Secret
Application**.

To sign in with an AWS console identity, run `aws login` or
`aws login --profile personal --region us-east-1`. Complete sign-in in your
browser and paste the AWS verification code into IrnBru. Subsequent commands
such as `aws sts get-caller-identity --profile personal` use that session.
IrnBru keeps the refresh token and signing key in the helper’s Keychain and
refreshes temporary credentials after command approval. When AWS expires the
session, run `aws login` again with the same profile.

Use `aws logout --profile personal` to remove the local session. Credentials
already issued expire on AWS’s schedule. Keep separate profiles for console
login and long-lived access keys when an operation requires the original keys.

### `gh`

**Today:** We ship a signed, patched GitHub CLI—an Isotope. Credential storage and
retrieval go through IrnBru’s helper and protected Keychain, with approval based
on the Verified Launcher and command. Reading, writing, and revealing a token
with `gh auth token` are separate authorization decisions. Releases are pinned
and verified before installation.

**Planned:** Automate daily upstream checks and reviewed Isotope builds/releases,
keeping patches minimal. Publishing a release must not silently change the
accepted package pin or grant credential access. See the
[release plan](docs/isotope-release-plan.md).
