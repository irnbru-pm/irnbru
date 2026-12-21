# IrnBru

> When I created Homebrew *you* were the only intelligence using it.

IrnBru is a new kind of Package Manager built for the agentic era.
We rebuilt Homebrew based on three beliefs that didn’t apply before.

&nbsp;


## Agents *must not* modify your stack
IrnBru installs approved packages as root. You can require Touch ID for approvals.

## Agents *must not* read your credentials
IrnBru hardens tools like `gh`, `vercel` and `aws` to
stop them storing their secrets in plaintext.

## Agents *must* obtain human approval
- Review what an agent wants to do before you grant access.
- Configure automatic approvals for each tool based on severity and caller.

&nbsp;


## Getting Started

**[Download IrnBru 1.0 RC4](https://github.com/irnbru-pm/irnbru/releases/download/v1.0.0-rc.4/IrnBru-1.0.0-rc.4.dmg)** · Apple Silicon · macOS 27+

This is the build we recommend for real-world testing. RC builds also offer
you subsequent prereleases. [0.6.0](https://github.com/irnbru-pm/irnbru/releases/tag/v0.6.0)
is still available if you’d prefer to wait for 1.0.

> [!TIP]
> Upgrading from 0.6.0? Quit IrnBru and replace it with the download above.
> The in-app updater can get stuck on **Updating…** during relaunch.

Drag IrnBru to `/Applications`, open it and enable the helper when prompted.
Open a new Terminal window and run `/opt/bru/bin/bru doctor`. Check where
your commands resolve before removing any existing tools. Put `/opt/bru/bin`
before Homebrew in your PATH. GUI apps may need their own PATH configuration.

If something breaks on your Mac, [open an issue](https://github.com/irnbru-pm/irnbru/issues)
with your macOS version and steps to reproduce it. Redact credentials and
personal details. [Report security issues privately](SECURITY.md).

```sh
$ bru i node   # approve in IrnBru, no `sudo`
$ ls -la $(which node)
lrwxr-xr-x  root wheel  /opt/bru/bin/node -> ../pkg/node/26.15.0/bin/node

$ npm i -g typescript   # approve in IrnBru
$ which tsc
/opt/bru/bin/tsc

$ bru i aws
$ aws login
$ aws s3 ls   # your AWS rules decide whether to ask
bucket.com
hole-with-sides.net
$ aws s3 rm s3://bucket.com/example.txt
irnbru: human approval requested, waiting for response…
```

&nbsp;


If you already use these CLIs, [review sign-out and provider revocation](Docs/Isotopes/sign-out.md) before migration.

## Execution Control

- Review the packages and dependencies requested by `bru install`.
- Configure automatic approval per app or agent harness
- Reuse [matching approvals](Docs/Integrations/verified-launchers.md#approval-windows)
  from the same running launcher. To disable reuse, uncheck **Remember matching
  approvals** in **Settings → General**.

> [!IMPORTANT]
> We bring modern macOS security primitives to the command line: codesigning &,
> strict identity verification, TCC, sandboxes, XPC, biometrics, etc. *Everything
> that counts.*

> [Docs/ADR/0010-helper-owned-engine-and-mac-approvals.md](./Docs/ADR/0010-helper-owned-engine-and-mac-approvals.md)

## Secret Storage & Exfiltration

Command line tools are stuck in the past often storing
secrets in plaintext that any agent or supply chain attack can read.
We patch vulnerable
tools to store their secrets in the macOS keychain and federate access based on
the sensitivity of the usage at the call site.

> [!WARNING]
>
> `gh` stores its bearer token securely in the keychain… right?
> 
> Bzzzzz! Sadly no. Anything on your computer can get your token by running this:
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

IrnBru integrates credential approval into [supported Hardened Tools](./Isotopes/README.md).
Approving a package installation grants no access to credentials.

> [!NOTE]
> We go all out. Our AWS credential provider exchanges access keys for short-lived
> STS credentials, supports MFA and chained roles, and separately gates commands
> that may need your original access keys as **Elevated Secret Application**.

> [docs/isotopes/aws.md](./Docs/Isotopes/aws.md)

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
- [Protected package store](Docs/ADR/0033-unified-package-store.md) · [Filesystem layout and configuration](Docs/ADR/0055-versioned-homebrew-kegs.md)
- [Verified Launchers](Docs/Integrations/verified-launchers.md) · [Intermediary permissions](Docs/Integrations/intermediaries.md)
- [Blessed Scripts](Docs/Integrations/blessed-scripts.md)
- [Isotopes](Isotopes/README.md) · [Release maintenance](Docs/Isotopes/isotope-builder.md)
- [Development](Docs/development.md) · [Architecture decisions for 1.0](Docs/ADR/README.md)

Shared security model: [domain language][domain], [architecture][architecture]
and [positioning][positioning].

[domain]: https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md
[architecture]: https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md
[positioning]: https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md

&nbsp;


## FAQ

### How is IrnBru like Homebrew?

(Mostly) what you already know is how it already works.

We use Homebrew’s formula, prebuilt packages (bottles), and dependency
graph. If you use `brew install jq`, the equivalent is `bru install jq`.
Dependencies come with it, `bru list` shows what’s installed, and
`bru upgrade jq` updates it. Packages live in versioned directories (kegs),
with an `opt` link that points to the active version.

> [Docs/ADR/0055-versioned-homebrew-kegs.md](./Docs/ADR/0055-versioned-homebrew-kegs.md)

### How is IrnBru unlike Homebrew?

- **Who owns the install?** You run `bru` as your normal user. A dedicated
  account prepares packages in a sandbox, and a privileged macOS helper
  installs the approved files under `/opt/bru`. The files belong to root,
  so an agent (or supply chain attack) running as you can’t overwrite an
  installed tool.
- **What runs during installation?** We install Homebrew Core formulae from bottles
  and translate their install hooks into deterministic, sandboxed file operations.
- **Where do packages look for configuration and data?** We rewrite Homebrew’s
  prefix paths so packages use `/etc` and `/var` at runtime. We leave both
  directories alone during installation. You’ll find configuration templates
  in `/opt/bru/etc`. Upgrades replace untouched templates and put new defaults
  beside edited copies with a `.default` suffix.
- **Versioned formula conveniences** Homebrew’s versioned formula tend to be
  keg-only where we try to help you out. Installing multiple pythons gives you
  a `python` that is the latest, and `python3.XX`s for each version.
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
> Bru handles supported hooks as file operations scoped to the staged
> keg. A script needs an individually reviewed exception covering the exact
> script and how it is called. It still runs as the preparation account
> with the worker’s network restrictions. Unsupported hooks stop the install.
>
> A separate privileged helper checks the staged files against the install
> review before installing root-owned kegs and links under `/opt/bru`.
> See the [package compatibility guide](./Docs/Packages/package-compatibility.md#hooks-and-runtime-configuration)
> and [Homebrew’s sandboxing documentation](https://docs.brew.sh/Supply-Chain-Security).
>
> </details>

### Can I install Homebrew casks?

Mostly no.
We support a subset of casks that only install files into `/opt/bru`.
IrnBrew manages a prefix. Nothing installs outside that prefix.
Casks do what they want and install where they want.
**We cannot secure that.**

You can install Codex with `bru i codex` and Claude Code with `bru i claude-code`.

> [!TIP]
> You can use [Package Manager Manager] to install
> and manage casks separately from Homebrew.

> [Binary cask compatibility](Docs/Packages/package-compatibility.md#binary-casks)

[Package Manager Manager]: https://mxcl.dev/package-manager-manager

## How about Linux & Windows?

Yes. If IrnBru gets sufficient usage I will port it to Linux and Windows (yes,
you read that right).

[Sponsorship REALLY Helps 🙌](https://github.com/sponsors/mxcl).

## Is IrnBru available *without* the `.app`?

No. We use the modern security protections of macOS *copiously*. Since I created
Homebrew Apple have progressively added security protections that have
(typically) only applied to `.app`s. IrnBru brings most of these protections to
the command line for the first time.

&nbsp;


## Tool integrations

- [PostHog CLI](Docs/Isotopes/hog.md) \
  Protect saved PostHog Cloud logins by region and project. SQL and generic API calls require review.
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
  can migrate the Homebrew cask. Sign in again after migration.
- [GPG signing](Docs/Integrations/gpg-signing.md) \
  Lets Git sign commits and tags with a launcher-selected OpenPGP key held by
  IrnBru.
- [SSH Agent](Docs/Integrations/ssh-agent.md) \
  Gates SSH authentication per key while keeping encrypted private keys in
  `~/.ssh`.

> [docs/isotopes.md](./Docs/Isotopes/README.md)

## Global installs with ecosystem package managers

We all use multiple package managers nowadays so install go, npm, etc. with
`bru` and packages in those ecosystems with `go install`, `npm install -g`, etc.

Small stubs route supported global installs through IrnBru. Like
`bru install`, they install approved packages as root without `sudo`.

- [uv and Python](Docs/Integrations/uv.md) \
  Use `uv python install 3.13` for a protected Python. Automatic downloads by `uv run` stay user-managed.
- [Rust toolchains](Docs/Integrations/rust.md) \
  Use `rustup toolchain install stable` and `rustup update`. Update rustup itself with `bru upgrade rustup`.
- [Cargo tools](Docs/Integrations/rust.md#cargo-tools) \
  Install or update with `cargo install crate` or `cargo binstall crate`. Set up Binstall separately with `bru install cargo-binstall`.
- [Node & npm](Docs/Integrations/node.md) \
  Install or update globals with `npm install -g package@latest`. Update Node with `bru upgrade node`.
- **Go tools** \
  Install or update with `go install golang.org/x/tools/gopls@latest`. Update Go itself with `bru upgrade go`.

See installed versions in IrnBru or with `bru list`.

&nbsp;


## License

IrnBru is licensed under Apache-2.0. The [LICENSE](./LICENSE) includes the applicable third-party terms and attributions.

> [Docs/provenance.md](./Docs/provenance.md)

> [!IMPORTANT]
> THERE IS NO CRYPTOCURRENCY OR TOKEN. IF YOU SEE ONE IT IS A SCAM.
