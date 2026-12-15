# Verified Launchers

IrnBru uses Verified Launchers to identify the app or executable that started a
command. Approval gates use that identity and the requested operation to decide
whether to allow it, deny it, or ask for approval.

## Add a launcher

1. Open **Verified Launchers** in the IrnBru sidebar and click **Add Launcher**.
2. Choose the app or executable you want IrnBru to recognize. Review the identity
   IrnBru shows.
3. Click **Save Changes**. To grant access, set a rule in the relevant tool’s
   approval gate. For example, you can allow a launcher to read GitHub pull
   requests and still require approval to create one. [GitHub CLI](../Isotopes/gh.md)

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

## Approval window focus and keyboard shortcuts

In **General**, set **Approval window focus** to **Only if the approval came
from the active app** to focus requests from the frontmost app and its
descendants. If an app runs terminal sessions through an independent helper,
expand **Additional app associations**, click **Add Association**, choose the
app, and select its bundled helper. For example, choose Stargate and select
`portal-sessiond`.

IrnBru also recognizes copies of that helper with the same signing identity.
Any session under the helper can trigger focus while the app is frontmost,
including background sessions. The association grants no permissions and
requires no launcher enrollment. Remove it with the minus button.

**Keyboard shortcut to approve** defaults to **Enter**. Choose **⌘ Enter**
to prevent a stray Return from approving a request, or **No keyboard shortcut**
to disable both shortcuts. These choices also apply to keypad Enter. Escape
still denies a request when the approval card takes focus.

## Approval windows

**Sustain approvals for a short window** is on by default. Change it during
onboarding or in General settings. Turning it off makes approvals one-time and
closes open windows.

For an eligible request from a signed, hardened launcher with library
validation enabled, **Allow** opens a window after the request succeeds.
The helper card and tool page offer **Allow once** and **Allow for 2 minutes**
when an eligible request uses a launcher with library validation disabled, a
launcher verified by its protected path, an unendorsed intermediary, or
ordinary SSH authentication. If library validation is disabled, the prompt
warns that code loaded into the launcher could use the approved access.
For a credential request through an unendorsed intermediary, the prompt names
the outermost verified parent application.

Each successful matching use restarts the two-minute timer. The IrnBru menu
bar menu counts open windows and shows the scope and time left for each one.
Choose **End window** to revoke it immediately.

**Flash the menu bar icon on auto-approval** is a separate setting in onboarding
and General settings. It is on by default. The icon briefly dims after
successful automatic approvals, including approvals from standing launcher
policies and script rules.

[Approval matching and expiry](../ADR/0057-two-minute-approval-windows.md) ·
[SSH Agent](ssh-agent.md) · [GPG Signing](gpg-signing.md) ·
[Blessed Scripts](blessed-scripts.md)
