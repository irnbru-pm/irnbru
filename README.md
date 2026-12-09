# IrnBru

## Homebrew Rebuilt for an Agentic World

When I created Homebrew you were the only intelligence using it.

Things have changed. We need a new kind of Package Manager.

## The Three Laws of IrnBru

- **Agents MUST NOT modify your stack**
  - Root owned installs gated by your fingerprint.
- **Agents MUST NOT read your credentials**
  - IrnBru hardens `aws`, `az`, `cf`, `doctl`, `firebase`, `flyctl`, `gcloud`,
    `gh`, `keyring`, `railway`, `supabase`, and `vercel` to keep secrets out of
    plaintext storage and route protected credential operations through IrnBru.
- **Agents MUST obtain human approval**
  - Application of secrets is almost as important as the secret itself.
  - All sensitive secret usage requires Human Approval gated by
    your fingerprint.
  - Fully configurable per severity level and app or CLI.

&nbsp;


## Getting Started

Download and drag the `.app` to `/Applications`

https://github.com/irnbru-pm/irnbru/releases/latest

> [!NOTE]
> Requires Apple Silicon and macOS 27+.


To update IrnBru, read the release notes on the releases page and download the
new DMG. Quit IrnBru from its menu-bar icon, replace `IrnBru.app` in
`/Applications`, then reopen it. It refreshes the enabled installer and bundled
`bru` command as needed. **Upgrade All** applies to packages and managed tools.
[IrnBru releases](https://github.com/irnbru-pm/irnbru/releases/latest)

&nbsp;


## Execution Control

- Review the packages and dependencies requested by `bru install`.
- Configure automatic approval per app or agent harness
- Remember matching approvals for specific apps for short durations

> [docs/adr/0010-helper-owned-engine-and-mac-approvals.md](./Docs/adr/0010-helper-owned-engine-and-mac-approvals.md)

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

> [docs/isotopes/gh.md](./Docs/Isotopes/gh.md)

## Applied Secret Usage

> The secrets manager should know *what the secrets do*.

We categorize use of secrets in applicable tools so you can configure sensible
defaults that prevent agents and malware deleting prod without a human in the
loop.

This happens at the *packaging layer* so it requires no plugins or
configuration. IrnBru brings just-works to approval policy for *all* tools.

> [!NOTE]
> We go all out. Our AWS credential provider exchanges access keys for short-lived
> STS credentials, supports MFA and chained roles, and separately gates commands
> that may need your original access keys as **Elevated Secret Application**.

> [docs/isotopes/aws.md](./Docs/Isotopes/aws.md)

### Verified Launchers

IrnBru normally identifies a launcher by its code signature. In **Verified
Launchers**, Node.js Foundation builds (including those installed by mise or nvm)
share the Node identity with an enrolled IrnBru Node. Python Software Foundation
and Xcode interpreters likewise share the Python identity. IrnBru checks each
executable’s own signature. Builds with unsafe runtime entitlements still require
approval. A signed uv grants no identity to the Python it downloads.

You can also use **Add Launcher** to select a native executable
installed under `/opt/bru`, then **Save Changes**. IrnBru checks the resolved
file and its parent directories for root ownership and write protection. If a
package upgrade points the command at a new versioned path, select it again.

A process running as root can replace the executable at an enrolled path.

> [!IMPORTANT]
> We bring modern macOS security primitives to the command line: codesigning &,
> strict identity verification, TCC, sandboxes, XPC, biometrics, etc. *Everything
> that counts.*

> [docs/ssh-agent.md](./Docs/Integrations/ssh-agent.md)

### Repeat approvals

For a standard request from a verified, hardened launcher, **Allow** remembers
matching requests for two minutes. Launchers with disabled library validation
or verified by protected installation path show **Allow once** and **Allow for
2 minutes** with an explanation of the caveat. Each successful use of that approval restarts its
two-minute timer. Timed denials expire two minutes after you issue them. The menu bar icon flashes on each auto-approval.
Open its menu to see the remaining time or choose **End window**. This applies
to approval requests including Git over SSH, signing, script reviews and package
removal. Package installs and upgrades require fresh approval.

Choose either preference during onboarding or in **General → On this Mac**.
Turning off **Sustain approvals for a short window** closes open windows.

> [docs/adr/0057-two-minute-approval-windows.md](./Docs/adr/0057-two-minute-approval-windows.md)

## Blessed Scripts

Add some YAML front matter to a script to:

- Approve specific tool executions
- Read saved named secrets
- Automatically install packages in a suitable sandbox
- Configure macOS sandbox restrictions

Running the script shows an approval gate or you can automatically approve usage
for specific apps or agent harnesses.

> [!TIP]
> ### Blessed Scripts Should
> - Give agents well defined, temporary escalations for tool use.
> - Make scripts for humans that help you keep your Terminal authorization gates at low-sensitivity.
> ### Blessed Scripts Should **NOT**
> - Propagate sensitive policies to other Verified Launchers; *instead define authorization gates*.

> [docs/blessed-scripts.md](./Docs/Integrations/blessed-scripts.md)

&nbsp;


## Documentation

- [Package compatibility and troubleshooting](Docs/Packages/package-compatibility.md)
- [Filesystem layout](Docs/adr/0033-unified-package-store.md) · [Configuration examples](Docs/adr/0034-keg-local-supplied-examples.md)
- [Blessed Scripts](Docs/Integrations/blessed-scripts.md)
- [Isotopes](Isotopes/README.md) · [Release maintenance](Docs/Isotopes/isotope-builder.md)
- [Development](Docs/development.md) · [Current plan](Docs/Planning/irnbru-integration-plan.md) · [Architecture decisions for 1.0](Docs/adr/README.md)
- [Architecture (ADRs)](Docs/adr/README.md)
- [Developing IrnBru](Docs/development.md)

Shared security model: [domain language][domain], [architecture][architecture]
and [positioning][positioning].

[domain]: https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md
[architecture]: https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md
[positioning]: https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md

## FAQ

### How is IrnBru like Homebrew?

We use Homebrew’s formula names, prebuilt packages (bottles), and dependency
graph. If you use `brew install jq`, the equivalent is `bru install jq`.
Dependencies come with it, `bru list` shows what’s installed, and
`bru upgrade jq` updates it. Packages live in versioned directories (kegs),
with an `opt` link that points to the active version.

> [docs/adr/0055-versioned-homebrew-kegs.md](./Docs/adr/0055-versioned-homebrew-kegs.md)

### How is IrnBru unlike Homebrew?

- **Who owns the install?** You run `bru` as your normal user. A dedicated
  account prepares packages in a sandbox, and a privileged macOS helper
  publishes the approved files under `/opt/bru`. The files belong to root,
  so an agent running as you can’t overwrite an installed tool.
- **What runs during installation?** We install Homebrew Core formulae from bottles
  and translate their install hooks into deterministic file operations. Formula
  scripts require an individually reviewed exception.
- **How do I run a specific version?** Packages can publish versioned commands
  side by side, such as `python3.14`, `initdb-19`, and `psql-19`. For PostgreSQL
  17–19, Homebrew creates the suffixed links in its post-install hook. Bru
  publishes them as package-owned links under `/opt/bru/bin` and removes them
  with the package. Run `initdb-19 -D /var/postgresql@19` as the database owner
  once that directory is writable, or choose a writable path in your home
  directory.
- **What can an agent do?** You choose which apps and agents can install
  packages through `bru`. Installing a tool grants no
  authority to use its credentials. For example, you can let an agent read
  pull requests with `gh` and require your fingerprint before it can reveal
  the token.

> [!NOTE]
> <details>
> <summary>What the Homebrew Core install sandbox allows</summary>
>
> Homebrew sandboxes its post-install steps. Bru narrows that further for Core
> installs. A dedicated account with no login shell prepares checksum-verified
> bottles in a private job directory. The worker can write to that directory,
> run a short allowlist of tools, and use HTTPS and DNS for downloads. The
> worker cannot access your user Keychain or write to your home directory
> or the live install prefix.
>
> Bru handles supported hooks as file operations scoped to the unpublished
> keg. A script needs an individually reviewed exception covering the exact
> script and how it is called. It still runs as the preparation account
> with the worker’s network restrictions. Unsupported hooks stop the install.
>
> A separate privileged helper checks the staged files against the install
> review before publishing root-owned kegs and links under `/opt/bru`.
> See the [package compatibility guide](./Docs/Packages/package-compatibility.md#hooks-and-runtime-configuration)
> and [Homebrew’s sandboxing documentation](https://docs.brew.sh/Supply-Chain-Security).
>
> </details>

### Can I install Homebrew casks?

Generally, no, casks are not supported.

**This is a security choice.**

We support well defined casks that only install to our prefix, eg
`bru install codex`.

> [!TIP]
> You can use [Package Manager Manager] to install
> and manage casks separately from Homebrew.

> [Binary cask compatibility](Docs/Packages/package-compatibility.md#binary-casks)

[Package Manager Manager]: https://mxcl.dev/package-manager-manager

## How about Linux & Windows?

Yes. If IrnBru gets sufficient usage I will port it to Linux and Windows.

[Sponsorship REALLY Helps 🙌](https://github.com/sponsors/mxcl).

## Is IrnBru available *without* the `.app`?

No. We use the modern security protections of macOS *copiously*. Since I created
Homebrew Apple have progressively added security protections that have
(typically) only applied to `.app`s. IrnBru brings most of these protections to
the command line for the first time.


&nbsp;


## Global installs with ecosystem package managers

We make small changes to a few tools through launcher stubs. Use familiar
commands like `npm install --global typescript`, `go install package@version`,
`cargo install crate`, or `cargo binstall crate`. Install `cargo-binstall`
separately with `bru install cargo-binstall`. Bru also supports toolchain installs
such as `rustup toolchain install stable`.

For supported global installs, the stub sends the request to IrnBru for
preparation and approval. Once you approve, IrnBru publishes an immutable,
root-owned installation under `/opt/bru` that you can manage alongside your
other packages. The stubs forward ordinary commands to the original tool.

Nobody can be a jack of all trades. Ecosystem package managers generally know
their own packages, versions, and build conventions better than Homebrew can.
We want you to use those package managers directly. They resolve and prepare
the install, and IrnBru handles review, publication, and inventory.

## Tool integrations

- [Rust toolchains](Docs/Integrations/rust.md) \
  Install rustup with Bru, then review Rust toolchains, components and targets before publishing them for all users.
- [Node & npm](Docs/Integrations/node.md) \
  Use `bru upgrade node` for the runtime and `npm install -g npm@latest` for npm and npx.
  Bru prepares global installs in a sandbox with lifecycle scripts disabled. A compromised
  dependency’s install hook cannot run. Approve the result to publish its commands under `/opt/bru`.
- **Go tools** \
  After installing or upgrading Go with Bru, run `go install golang.org/x/tools/gopls@latest` and approve publication under `/opt/bru/bin`.
  Managed installs use the public Go module proxy and build with cgo disabled. Project-local installs and installs with `GOBIN` configured use Go directly.
  See installed tools with `bru list` and remove one with `bru uninstall go/golang.org/x/tools/gopls`.
- [Vercel](Docs/Isotopes/vercel.md), [Firebase](Docs/Isotopes/firebase.md), [Supabase](Docs/Isotopes/supabase.md), and [Railway](Docs/Isotopes/railway.md) \
  Sign in with each provider’s CLI. IrnBru stores the session in Keychain and checks the launcher before use.
- [Azure CLI and DigitalOcean CLI](Docs/Isotopes/azure-and-digitalocean.md) \
  Use the provider’s browser login. IrnBru gates access to the Azure user cache or the selected DigitalOcean context.
- [AWS CLI](Docs/Isotopes/aws.md) \
  Supplies temporary credentials for the selected profile and gates commands
  that need the original access keys.
- [GitHub CLI](Docs/Isotopes/gh.md) \
  Keeps tokens in the protected Keychain and gates reads, writes, and token
  disclosure separately.
- [flyctl](Docs/Isotopes/fly.md) \
  Uses Fly’s browser login and command tree. IrnBru stores the session in Keychain and gates access by launcher and command.
- [Cloudflare CLI](Docs/Isotopes/cf.md) \
  Stores OAuth profiles in the helper’s Keychain and gates Cloudflare API commands.
- [Google Cloud CLI](Docs/Isotopes/gcloud.md) \
  Keeps user OAuth credentials in the helper’s Keychain. Set launcher rules
  and review credential requests in the Google Cloud CLI sidebar page. Setup
  can migrate the Homebrew cask and its user accounts.
- [GPG signing](Docs/Integrations/gpg-signing.md) \
  Lets Git sign commits and tags with a launcher-selected OpenPGP key held by
  IrnBru.
- [SSH Agent](Docs/Integrations/ssh-agent.md) \
  Gates SSH authentication per key while keeping encrypted private keys in
  `~/.ssh`.

> [docs/isotopes.md](./Docs/Isotopes/README.md)

## License

IrnBru is licensed under Apache-2.0. The [LICENSE](./LICENSE) includes the applicable third-party terms and attributions.

> [Docs/provenance.md](./Docs/provenance.md)
