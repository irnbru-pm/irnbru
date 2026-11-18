# Configure SSH when enabling the agent

Enabling the SSH agent must make normal SSH clients use it. The authenticated
Enable action prepends one marked, global `IdentityAgent` directive to
`~/.ssh/config`, pointing at IrnBru's existing socket. OpenSSH uses the first
obtained value: this intentionally overrides existing configured agents for all
hosts, including those in Include files. It introduces no Host/Match stanza and
preserves the original file bytes, so existing host scopes and other options
remain intact. Command-line overrides and alternate `-F` files still work.
See [OpenSSH ssh_config](https://man.openbsd.org/ssh_config).

The checkbox explains this change directly beneath it. Disabling removes only
the exact managed block. Moved, duplicated or edited markers fail with a repair
message, rather than guessing which settings to delete. Settings changed outside
the block survive disabling. No shell environment, system SSH configuration,
private keys, passphrases, other agent service, or other SSH options are changed.
This is routing, not exclusive mediation: normal SSH fallback mechanisms remain.

Only explicit enable/disable actions modify the file, after existing machine
authentication. Launching the app or importing a passphrase does not silently
rewrite it. Existing enabled installations can disable and re-enable to opt in.
If the socket cannot start, the operation reports failure; it never silently
switches SSH to a different agent.

Use private, user-owned directory/file descriptors, no-follow opens, bounded
regular-file reads, and an exclusive IrnBru lock. Refuse symlinks, hard-linked
config files, unsafe permissions and unowned files. Before each modification,
save original bytes to a unique mode-600 `.config.irnbru-backup.<UUID>` inside
`~/.ssh`. Publish a mode-600 replacement with atomic rename after checking the
original bytes again. Do not run `ssh -G` on the user's config to validate it:
Match exec directives could execute arbitrary commands.

Save protected agent settings as part of the operation; if that save fails,
restore the previous file only if the replacement is still unchanged. Otherwise
preserve the intervening edit and report recovery instructions. The filesystem
and Keychain are not a shared transaction: a process crash may leave routing and
the saved enabled setting out of sync. A subsequent explicit toggle reconciles
routing; backups preserve earlier content. Editors do not share IrnBru's lock,
so an edit can also race the final compare/rename. This mutable user file never
confers authority: every signature still requires the existing protected gate.

Tests use temporary configurations, including a real `ssh -G` invocation with
only fixture text, without contacting a server or modifying the user's files.
