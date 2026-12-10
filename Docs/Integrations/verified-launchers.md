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

For the approval options each verification method can use, see
[Approval windows](../adr/0057-two-minute-approval-windows.md). For rules that
apply to SSH keys, signing keys, or scripts, see [SSH Agent](ssh-agent.md),
[GPG Signing](gpg-signing.md), and [Blessed Scripts](blessed-scripts.md).
