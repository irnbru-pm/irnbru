# GitHub CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed build of the patched GitHub CLI. |
| Upstream signature | GitHub signs the 2.103.3 macOS executable with Developer ID Application (team `VEKTX9H2N7`). Both the arm64 ZIP and the universal installer contain a signed executable. The outer `.pkg` has no installer signature. [Upstream artifacts](https://github.com/cli/cli/releases/tag/v2.103.3) |
| Why this integration | Upstream gh uses its own credential store. The patch routes token lookup, replacement and deletion through IrnBru so the helper can distinguish an API request from an explicit `gh auth token` disclosure. |

IrnBru ships a signed, patched GitHub CLI called an Isotope. Install it and
sign in with the managed binary:

```sh
/opt/bru/bin/bru install gh
/opt/bru/bin/gh auth login
/opt/bru/bin/gh auth status
```

Choose your GitHub host and follow the login prompts. Keep the IrnBru menu bar
app running. The patched CLI sends credential storage and retrieval requests
to its helper, which holds the token in a private Keychain access group.
For subsequent commands, check that `command -v gh` points to
`/opt/bru/bin/gh`. For a Keychain-backed login, clear any token override for
your host, such as `GH_TOKEN` or `GITHUB_TOKEN`.

## Why we patch gh

The official GitHub CLI uses [`/usr/bin/security` to read your token](https://github.com/cli/cli/blob/trunk/docs/macos-keyring.md)
on macOS. If Keychain lets `security` read that item without prompting,
a dependency’s `postinstall` script running as you can call the same program
and get the same token.

When you sign in with IrnBru’s patched `gh`, the helper stores your token
in a private Keychain access group that `security` can’t read. If the script
tries `gh auth token` instead, IrnBru checks your disclosure rule. You can
allow `gh pr list` and deny `gh auth token` for the same launcher.

## Expiring tokens

The pinned 2.103.3 build supports `gh auth login --expiring`. Starting with
[GitHub CLI 2.108](https://blog.github.com/changelog/2026-12-16-github-cli-expiring-tokens-by-default-for-new-logins-ga/),
new browser sign-ins request expiring tokens by default. Existing logins
and caller-supplied tokens are unchanged.

For a managed expiring login, gh stores the access and refresh tokens together
under the account. There is no separate host-default token. When an authorized
command such as `gh pr list` renews that pair internally, IrnBru saves it
without another prompt. Explicit `gh auth refresh` still asks for approval,
even with Write Access. A failed save may require signing in again.

For Git over HTTPS, use `/opt/bru/bin/gh auth setup-git` with Git 2.46 or
later. Avoid caching the output of `gh auth token` or exporting it as a
long-lived environment override. Only gh’s managed copy gets refreshed.

## What approval covers

IrnBru identifies the Verified Launcher that started the command and applies
its policy to the requested use of the credential. For example, in a GitHub
repository, `gh pr list` reads pull requests and `gh pr create` writes one.
You can allow routine reads while requiring approval for writes.
`gh auth token` requests **Secret Disclosure**. Approving that request
prints a reusable bearer token. Use `gh auth status` to check a login.

With **Remember matching approvals** enabled, IrnBru can ask once for
`gh auth login`, `refresh`, `logout` or `switch`. Check the accounts and
scope changes in the prompt. For example, **Refresh** lets this invocation
read and replace the account credential, remove the obsolete token format
and update the host default. **Sign Out** may also activate the remaining
account if the prompt names it.

Each Keychain operation still goes through the helper. Approval ends when
the sequence completes, the process exits, you end the grant, or five
minutes elapse, whichever comes first. Ending it leaves completed changes
in place. An unexpected account, credential change, unsupported option or
ambiguous selection can require another prompt. A separate command needs
its own decision, even during a normal write window.

With approval windows enabled, choosing **Allow** on a standard write request lets the same launcher process
repeat that access level for the same credential. Each successful use of the approval
restarts the timer set in General settings. A write approval cannot release a token.

A timed approval for **Secret Disclosure** has its own window. The same
launcher can repeat `gh auth token` for the same credential and task with
the same executable path and arguments. Changing an argument falls outside
that window. For a single disclosure, choose **Allow once** when offered
or disable approval windows in General settings before requesting the
token. Choose **End window** in the menu bar to stop reuse. Ending a window does not revoke
a token already printed. [Approval windows](../ADR/0057-two-minute-approval-windows.md)

The GitHub Credentials table shows each account, when its credential was first
saved, and how often a token was returned to `gh auth token` on this Mac.
When a host’s default token matches exactly one account, **Host Default** shows
the hostname on that account’s row. Both use that account’s launcher rules
while the match holds. A separate host-default row has its own rules.
The row uses the earliest save date and
sums the disclosure counts for both entries. **Mixed** means their Keychain
settings differ for that column.
To remove a local login, run `gh auth logout` and select the account. To
invalidate a token already disclosed, revoke it on GitHub.

## IrnBru’s GitHub API requests

By default, IrnBru uses the default github.com profile provided by `gh` for
manual and daily app update checks and release notes lookups. These requests
use the signed-in account’s rate limit and follow the usual credential approval
rules. If `gh` is missing or returns no HTTP response, IrnBru tries anonymously.
To always use anonymous requests, turn off **Use gh for IrnBru’s GitHub API
requests** under **GitHub CLI → Credentials**.

## Installation and updates

First installation requires internet access. IrnBru verifies the selected
artifact’s digest and signing identity. Installing or updating the binary
does not grant it standing permission to use a credential. Compatible updates are available independently of app releases. See the [Isotope source and verification
details](../../Isotopes/README.md) and [release maintenance guide](isotope-builder.md).

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | View issues and pull requests, or make a GET request through `gh api`. |
| Local Write | Clone a repository, check out a pull request, or download release assets. |
| Write Access | Change repository state, such as opening a pull request or updating an issue. |
| Secret Disclosure | Print the login token or request a runner registration token via the API. |

For relative REST routes, `gh api` uses **Read Only** for GET and HEAD and **Write Access** for POST, PUT, PATCH and DELETE. Adding fields implies POST unless you specify the method. Caching a read requires **Local Write**. Inline GraphQL queries and mutations use read and write access respectively.

These defaults also apply to new routes. Known credential responses require **Secret Disclosure**, but a new endpoint that returns a credential can inherit ordinary read or write access until IrnBru adds an exception.

Actions job, step, run and attempt logs qualify for **Read Only** when the signed CLI reports redirect redaction and tracing is off. This includes `--allow-escape-sequences`, which changes terminal output. On a failed redirect the CLI shows the origin and replaces the rest with `/<REDACTED>`. Older clients, verbose output and cached log downloads still require review.

File-backed API input, custom hosts, unsupported options and certain download redirects use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/GitHubPolicy.swift)
