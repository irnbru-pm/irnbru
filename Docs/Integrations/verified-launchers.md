# Verified Launchers

IrnBru uses Verified Launchers to identify the app or executable that started a
command. Approval gates use that identity and the requested operation to decide
whether to allow it, deny it, or ask for approval.

## Add a launcher

1. Open **Verified Launchers** in the IrnBru sidebar and click **Add Launcher**.
2. Choose the app or executable you want IrnBru to recognize. Review the identity
   IrnBru shows.
3. Click **Save Changes**. Open the hardened tool, select a credential and
   use **+** under **Execution Control** to add the saved launcher. Review
   its access levels and save any changes.

### Preset defaults

- **ChatGPT / Codex** endorses the signed Codex CLI and Codex (Aperitif) helpers.
  Only Aperitif gets an exception for disabled library validation. The GPU
  and renderer helpers remain unselected.
- **Claude / Claude Code** lets Claude Code share Claude’s policies. Choose
  **Choose Application or Executable…** and select the CLI directly to give
  it independent permissions.
- **Rex** endorses the signed `rex` daemon, including the copy Rex runs from
  Application Support. **Allow detached processes** starts enabled for both
  **Rex** and **herdr**. Detached processes still need a previously verified
  launch chain. SSH always requires a live launcher.

These defaults apply when you first add a preset. Rescanning a saved
launcher preserves your choices.

### Terminal shells

When you first add Rex, Terminal, iTerm2, Ghostty or a protected IrnBru
installation of herdr, IrnBru allows Apple-signed zsh as an intermediary.
Commands in `.zshrc` or a script you run with `source` execute in that same
shell and can use the terminal’s permissions. If zsh starts another shell
or Python to run a script and both interpreters remain in the process chain,
the command cannot inherit the terminal’s permissions. IrnBru counts live
interpreters, so a process replaced by `exec` no longer counts.

Select **Revoke** beside
**Signed · com.apple.zsh** and save to turn it off. Rescanning preserves
that choice. Other shells need their own [approval](intermediaries.md).

## Which credential a rule covers

Each AWS profile, GitHub account, Google Cloud account, Cloudflare profile,
DigitalOcean context, Supabase profile, Vercel configuration and Keyring
service/account pair has its own launcher list and **Default Policy**.
New launcher rows start with that credential’s default settings. A launcher
without an explicit rule follows the default for the requested credential.
Removing its row restores that behavior.

For example, you can allow writes from a terminal in the AWS development
profile and require approval in production, even when both roles use the
same source keys. The command selects the profile at runtime. Selecting a
row in IrnBru only changes which rules you edit.

Azure CLI shares one cache across accounts and tenants. Firebase CLI shares
one record across logins. Their rules cover all accounts in that store.
Fly.io and Railway each have one managed login.

Launcher identity, helper endorsements and runtime exceptions are shared
across tools. Authorization History shows requests for the whole tool.

## Code signatures

IrnBru normally verifies a launcher by its code signature. Node.js Foundation
builds, including those installed by mise or nvm, can share the Node identity
with an enrolled IrnBru Node. Builds signed by the Python Software Foundation
and Xcode’s Python interpreter can share the Python identity. IrnBru checks each
executable’s own signature, so Python downloaded by `uv` has to qualify on its
own. Unsafe runtime entitlements still require approval.

## Protected executables under `/opt/bru`

You can also enroll an eligible native executable installed under `/opt/bru`
by its resolved path. IrnBru checks that the executable and its parent
directories are root-owned and that only root can write to them. If a package
upgrade points the command to a new versioned path, add the executable at the
new path and save again. Root can replace an executable at an enrolled path.

### Using herdr

Choose **herdr** and check that the path matches the executable behind
`/opt/bru/bin/herdr`. A command launched directly by herdr can use its
rules. In a pane, Apple-signed zsh can pass on those rules by default.
Check the recorded caller in the tool’s Authorization History.

## Approval window focus and keyboard shortcuts

In **General**, set **Approval window focus** to **Only if the approval came
from the active app** to focus requests from the frontmost app and its
descendants. For requests that come through a separate launcher, expand
**Additional app associations**, click **Add Association**, and choose the
app that will be frontmost.

- Under **Verified Launcher**, choose the launcher shown on the approval.
  For example, choose Portal and select Rex, then repeat for Stargate.
  If Rex is missing, add it in **Verified Launchers** first.
- Under **Bundled Helper**, select a helper inside the app. Copies with
  the same signing identity also match, even outside the app bundle.

**Different Team ID** means the two apps have different signing teams.
Check both IDs and confirm you expect the apps to work together. Any session
using the selected launcher or helper, including a background session, can
trigger focus while the associated app is frontmost. The association grants
no permissions. Remove it with the minus button.

**Keyboard shortcut to approve** defaults to **Enter**. Choose **⌘ Enter**
to prevent a stray Return from approving a request, or **No keyboard shortcut**
to disable both shortcuts. These choices also apply to keypad Enter. Escape
still denies a request when the approval card takes focus.

## Approval windows

An Isotope waits for your decision without a deadline while the requesting
process and its connection to the helper stay alive. The approval window
only governs reuse after approval.

**To disable reuse**, open **Settings → General → On this Mac** and
uncheck **Remember matching approvals**. This closes open approval windows
immediately, including those for verified AWS and Git commands. Each manual
approval then applies to a single request, even if the same command asks
again. Saved launcher rules and Blessed Script permissions still apply.

Reuse is on by default. Choose 1, 2, 5 or 10 minutes in General. The default
is 5 minutes. Changing the duration also closes all open windows.

**Allow Once** covers matching credential reads by that running command for
up to five minutes when reuse is enabled. Repeated reads do not reset this
limit. Starting the same command again requires a new decision unless a
separate rule or timed window applies. **Deny** blocks the same command's
further requests for up to five minutes. Rerun the command to try again.

Saves, deletions and sensitive AWS operations do not inherit a read approval.
SSH, GPG and Git credential helper requests have separate rules.

For an eligible request from a signed, hardened launcher with library
validation enabled, **Allow** opens a window after the request succeeds.
The helper card and tool page offer **Allow Once** and a timed option such as **Allow for 5 Minutes**
when an eligible request uses a launcher with library validation disabled, a
launcher verified by its protected path, or
ordinary SSH authentication. If library validation is disabled, the prompt
warns that code loaded into the launcher could use the approved access.

A window belongs to one running launcher. Starting a second copy of the
same app or restarting the launcher requires a separate decision. IrnBru
verifies the managed AWS launcher and supported Git steps on every request.
For example, two direct AWS commands from that launcher can share a window
when the profile chain, access level, task and other approval details match.
Running the same command from a different launcher cannot use that window.

If an unverified process sits between the launcher and the tool, IrnBru can
show the parent app for context. **Allow Once** applies to this invocation.
For an eligible shell or Python executable, checking **Always Trust** and confirming saves a
permanent exception under **Verified Launchers**. Any project code run
through that executable by the launcher can use its permissions. Read
[the risks and alternatives](intermediaries.md) before enabling it.
Use **Revoke** and save to remove an exception.

Each successful matching use restarts the selected timer. The IrnBru menu
bar menu counts open windows and shows the scope and time left for each one.
Choose **End window** to revoke it immediately.

**Flash the menu bar icon on auto-approval** is a separate setting in onboarding
and General settings. It is on by default. The icon briefly dims after
successful automatic approvals, including approvals from standing launcher
policies and script rules.

[Approval matching and expiry](../ADR/0057-two-minute-approval-windows.md) ·
[SSH Agent](ssh-agent.md) · [GPG Signing](gpg-signing.md) ·
[Blessed Scripts](blessed-scripts.md)
