# SSH Agent

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | The existing SSH client connects to IrnBru’s signing agent over `SSH_AUTH_SOCK`. Apple’s system client runs unchanged. |
| Upstream signature | macOS signs `/usr/bin/ssh` (`com.apple.ssh`) and `/usr/bin/ssh-agent` (`com.apple.ssh-agent`) with Apple’s OS signing identity. |
| Why this integration | The SSH agent protocol lets IrnBru authorize each signing request without patching the client. IrnBru supplies the agent endpoint to bind approvals to the launcher and enrolled key. [Client configuration](../ADR/0050-ssh-agent-client-configuration.md) |

IrnBru can authorize SSH public-key authentication each time a client asks to
use an enrolled key. The encrypted private key stays in its OpenSSH file.
IrnBru stores its passphrase in the helper’s protected Keychain.

## Enroll a key and connect

1. Open **SSH Agent** in IrnBru. Select an encrypted Ed25519 or ECDSA OpenSSH
   private key directly inside `~/.ssh`. To create one, run
   `ssh-keygen -t ed25519`, choose an unused filename and enter a passphrase.
2. Choose **Import Passphrase**. IrnBru decrypts the key to verify its identity
   and records its path, fingerprint and encrypted-file digest. Configure the
   key’s approval policy for the launchers that will use it.
3. Enable the agent and approve the configuration change. Register the matching
   **public** key with the server or service you want to access.
4. Connect normally with `ssh user@host`, substituting your login and host.
   A fresh public-key authentication request uses the key’s gate. An existing
   multiplexed SSH connection may already be authenticated.

To list the public identities offered by IrnBru, point this one command at its
socket. This also checks that the agent is running:

```sh
SSH_AUTH_SOCK="$HOME/.local/share/irnbru/ssh-agent.sock" ssh-add -L
```

## How SSH selects the agent

Enabling the agent prepends a marked global `IdentityAgent` directive to
`~/.ssh/config`. OpenSSH takes the first configured value, so this selects
IrnBru for all hosts, including those in included files. Programs that consult
only `SSH_AUTH_SOCK` need the socket path explicitly. A command-line override
or an alternate SSH config can also select a different agent.

Disabling removes the managed block. Each config edit first saves the previous
contents to a private `~/.ssh/.config.irnbru-backup.<UUID>` file. If you edited,
moved or duplicated the markers, follow the repair message and compare your
config with the backup before toggling again. See the [client configuration
design](../ADR/0050-ssh-agent-client-configuration.md).

## What the gate protects

The agent lists public identities and signs SSH authentication packets,
including host-bound authentication. The helper checks the requested key,
packet, live caller and policy before releasing a signature. It rejects
arbitrary data signing, including Git’s SSH-format signatures. For Git commit
and tag signatures, use [GPG signing](gpg-signing.md).

If a key is unavailable, check the support status, ownership and permissions
of the file. Enrollment requires a regular, user-owned encrypted key file.
Symlinks, plaintext keys and unsupported formats cannot be enrolled. Changing
the file, even just its passphrase, requires importing the passphrase again.

Removing a file-backed enrollment deletes its saved passphrase and metadata.
Anyone who separately holds the file and passphrase can still use the key.
For keys marked as held in Keychain, removal can delete the private key itself.
See the [file-backed key design](../ADR/0049-file-backed-ssh-keys.md).

## git + ssh

Turning on **SSH Agent** configures the global Git SSH transport for existing
repositories and new clones. Turning off the agent removes the managed global
command. IrnBru keeps your launcher permissions for the next time you enable it.

In **SSH Agent**, select a key. Each Verified Launcher has one allow/deny track
with three columns. **Git reads** covers clone, fetch, pull, listing refs and
remote archives. **Git pushes** includes force pushes and ref deletion where
the server permits them. **Other SSH** includes shell logins and file transfers.
To let an editor fetch and push while blocking shell logins, move **Allow
through** to Git pushes and **Deny from** to Other SSH, then save. Requests
between the two handles need approval. The key’s **Default Policy** applies to
verified launchers without a row.
A verified running script’s matching `git-ssh` grant covers use of the selected
key for that Git operation. An explicit Git denial on the selected key takes precedence. Prompts show the
destination, repository and remote service. If IrnBru recognizes Apple or IrnBru Git and its
SSH transport but has neither a matching script grant nor a verified launching app, each operation requires
one-time approval. This can happen when an app update moves a running helper. Ordinary SSH authentication
also requires one-time approval when the launcher cannot be verified. A Git request
whose transport cannot be verified requires one-time SSH approval and still respects
an applicable explicit denial.

The helper recognizes Apple and IrnBru versions of Git and OpenSSH. Git must
launch SSH directly with the managed transport options. The transport opens a
fresh connection and requires a known host key. Use the server’s hostname.
Git’s usual configuration precedence applies. A custom local SSH command or
environment override can supersede the global default. The helper grants Git
permissions only to the verified transport. General SSH grants and credentials
available outside IrnBru retain their own authority.

## Repeat approvals

A timed Git read approval covers the same Git service. For example,
`git ls-remote` and `git fetch` can share an approval. A remote
`git archive` uses a separate service and may prompt again.

A push still requires its own authorization. Approving a timed push replaces
matching fetch and archive windows with one **Git push + read** window. Both operations must use the same key, launcher process, task context, destination and repository. A successful matching push or read restarts the shared timer.

If an unverified helper launches Git, only one-time approval is available.
For a verified launcher, new Git
processes can reuse the window when IrnBru verifies each one in the same
position in the chain. For example, a pull that starts a separate fetch has
two Git steps. A direct fetch has one and needs its own approval in this case.

End the window from the menu bar to revoke both permissions immediately. Expiry also ends both. Choosing **Allow once** leaves existing windows unchanged. Git approvals never cover ordinary SSH connections.
