# How IrnBru works

Suppose you let your agent run `npm install`. Did you also mean to let a
dependency’s `postinstall` script print your GitHub token?

Whether Terminal or an agent starts [a local install](Integrations/node.md#project-local-installs),
the script runs as you. IrnBru’s copy of [`gh`](Isotopes/gh.md) checks the
request when the script asks for the token. If the script inherits the
launcher’s permissions, it can use whatever you’ve allowed that launcher
to do. That’s why reading pull requests and revealing the token have
separate rules.

## What can I let my agent do?

Installing a tool, using a credential and revealing it are separate decisions.

- **Install** — Review the packages and their dependencies before they go
  into `/opt/bru`. Installing `gh` gives the caller no GitHub permissions.
- **Use** — Let ChatGPT read pull requests and ask before opening one.
  Give Terminal different rules for the same account.
- **Reveal** — Deny `gh auth token`. Keychain storage alone wouldn’t help
  if anyone could ask the CLI to print the token.

Sign in with the [hardened CLI](Isotopes/README.md). IrnBru mediates access
to that login through its Keychain helper. An exported `GH_TOKEN` or a
plaintext copy on disk is still available to processes that can read it.

The [AWS CLI](Isotopes/aws.md)
can exchange access keys for short-lived STS credentials, including with MFA
and chained roles. Commands that need the original keys get a separate
**Elevated Secret Application** check.

## Will it keep asking?

Set automatic approvals per tool and [Verified Launcher](Integrations/verified-launchers.md).
A [matching approval](Integrations/verified-launchers.md#approval-windows)
can cover repeat requests from the same running launcher. Turn that off in
**Settings → General → Remember matching approvals**. A
[shell or interpreter](Integrations/intermediaries.md) between the launcher
and the tool can change which rules apply.

For a recurring job, [bless a script](Integrations/blessed-scripts.md).
Declare tool permissions and named secrets in its YAML header, review the
script and endorse the launcher that should run it. Now your agent can
deploy to staging without a general AWS write grant. Put the staging target
in the reviewed script. Arguments and imported code can change without
changing the script. A blessing alone neither installs dependencies nor
sandboxes the script.

## Can I keep using Homebrew?

Yes. During setup, skip migration or uncheck **Uninstall migrated packages
with brew rm**. Put `/opt/bru/bin` first in your `PATH`, open a new shell
and check `command -v gh` before signing in.

```sh
bru doctor
bru install jq
bru list
bru upgrade jq
```

IrnBru uses Homebrew’s formula metadata, dependency graph and prebuilt
packages (bottles). A [sandboxed worker](ADR/0042-generic-preparation-and-reviewed-script-exemptions.md)
prepares checksum-verified bottles under a dedicated account. It can fetch
downloads and run approved tools, but can’t read your Keychain or write
outside its private job directory. Supported hooks become scoped file
operations. Script exceptions cover the exact script and invocation.
They run with the worker’s restrictions. Unsupported hooks stop the install.

See also [Homebrew’s sandboxing model](https://docs.brew.sh/Supply-Chain-Security).

A separate helper checks the staged files against the approved plan and
installs them as root. Code running as you can still edit your project.
It can’t overwrite IrnBru’s copy of `node`.

### Where did my files go?

- [Versioned kegs](ADR/0055-versioned-homebrew-kegs.md) live in
  `/opt/bru/pkg`. The `/opt/bru/opt/jq` link selects the active version.
  Keg-only formulae may have no public command. With multiple Pythons,
  check `command -v python` and `command -v python3.11`. An unversioned
  command in a keg’s `libexec` stays private to that keg.
- [Configuration templates](Packages/package-compatibility.md#files-and-supplied-defaults)
  live in `/opt/bru/etc`. Upgrades leave edits intact and put new defaults
  alongside them as `.default`. Ordinary runtime paths point to `/etc`
  and `/var`. Installation leaves those directories alone.

### What about casks?

Try `bru install codex` or `bru install claude-code`. Only
[eligible binary casks](Packages/package-compatibility.md#binary-casks)
fit inside the protected prefix. For other casks, keep Homebrew or try
[Package Manager Manager](https://mxcl.dev/package-manager-manager).

### What about global installs?

With IrnBru’s tools first on your `PATH`, supported global installs go
through the [same protected store](ADR/0033-unified-package-store.md).
Use `bru list` to see what IrnBru manages.

| Tool | Install or update | What to watch for |
| --- | --- | --- |
| [Node](Integrations/node.md) | `npm install -g typescript@latest` | Update Node with `bru upgrade node`. |
| Go | `go install golang.org/x/tools/gopls@latest` | Use one versioned package with standard Go settings. Custom `GOBIN`, private modules or extra flags can send the install straight to Go. Update Go with `bru upgrade go`. |
| [Python](Integrations/uv.md) | `uv python install 3.13` | Automatic downloads by `uv run` stay user-managed. |
| [Rust](Integrations/rust.md) | `rustup toolchain install stable`, then `rustup update` | Update rustup with `bru upgrade rustup`. |
| [Cargo](Integrations/rust.md#cargo-tools) | `cargo install ripgrep` or `cargo binstall ripgrep` | Install Binstall separately with `bru install cargo-binstall`. |
| [mise](Packages/mise.md) | `bru upgrade mise` | Tools installed by mise stay user-managed. |

## Why do I need the Mac app?

You can work entirely in Terminal after setup. Keep IrnBru in the menu bar
to review requests and approve them with Touch ID. The
[app and its helpers](ADR/0010-helper-owned-engine-and-mac-approvals.md)
use code signatures and XPC to check who’s asking and keep privileged work
out of your shell. You don’t run `bru` with `sudo`.

Linux and Windows ports depend on demand. [Sponsorship helps](https://github.com/sponsors/mxcl).
