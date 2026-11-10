# Local installation

Run from this checkout as a macOS administrator:

```sh
./scripts/install.sh --check
./scripts/install.sh
```

You need Rust (the repository pins its toolchain) and Apple's command-line
developer tools, plus the `Developer ID Application: Max Howell (ZU76A67LGU)`
signing identity in your Keychain. This local source installer requires that
identity; it does not fall back to ad-hoc signing. The script builds and signs
as your user before asking
`sudo` to perform installation. macOS 12 or later is required by the AV client;
individual bottles may require newer macOS versions.

The installer creates a hidden `irnbru` account and group with a free ID between
400 and 499, a disabled login shell, and `/var/empty` as its home. It refuses
incompatible existing identities and unexpected directory owners or symlinks.

The layout is:

- `/opt/bru/libexec/bru`: owned by `irnbru:irnbru`, mode 6555 (setuid and setgid).
- `/opt/bru/libexec/bru-worker`: root-owned, mode 755, never setuid.
- `/opt/bru/bin/bru` and `/opt/bru/bin/brx`: symlinks to the protected entrypoint.
  `brx` implies `bru exec`.
- `/opt/bru/pkg`, `opt`, command/library directories, `.state`, and `tmp`:
  owned by `irnbru`, without group or other write permissions.
- `/opt/bru` and `libexec`: root-owned, without group or other write permissions.
- `/opt/bru/var/cache/bru`: small lookup caches, owned by `irnbru`. Bottles stream
  directly into extraction and are never cached. Package operations automatically remove
  tarballs left by earlier versions.
- `/etc/paths.d/bru`: contains `/opt/bru/bin` for new login shells.

`bru` itself rejects root. Run it without sudo. The installer acquires the same
exclusive lock as package operations before replacing the binaries. Rerunning
it updates the binaries while preserving packages and service data.

The installer signs `bru` with Developer ID, identifier `dev.mxcl.bru`,
Hardened Runtime, and no entitlements. AV requires that identifier and Apple's
Developer ID certificate chain for team `ZU76A67LGU`. The root-owned
`/opt/bru/libexec/av-client.json` records the package UID/GID using enrollment
schema 2; it no longer pins a build hash.

## Package metadata

Package resolution fetches fresh official-core metadata through a shared HTTP
client, with up to eight requests in flight. Dependencies are fetched as they
are discovered and shared dependencies are requested once per resolution.
`outdated` also fetches concurrently. `exec` keeps installed versions
and only fetches missing packages.

Use `time bru plan PACKAGE...` to measure resolution without installing.
There is no persistent formula-metadata cache. Requests require HTTPS, disable
redirects and environment proxies, and enforce timeouts and a 2 MiB body limit.

## Downloads and interruption

bru checks bottle sizes alongside downloads with up to 16 concurrent HEAD
requests, reusing registry tokens and HTTP connections. Bytes and speed appear
while sizes are unknown; the percentage bar appears once the complete total,
including queued bottles, is known. Token prefetch gets two seconds and background
size checks get five seconds. Slow size checks never delay downloads or activation.

Up to 50 bottles download concurrently, with tar extraction consuming the HTTP
stream. A download slot is released when its response body finishes, before
waiting for extraction or relocation. Local preparation has no separate cap. Hooks
and activation start as soon as the next package in dependency order is ready,
while other packages continue downloading and preparing. Activation stays serial.
If a later package fails, earlier successful installations remain installed.

Ctrl-C, SIGTERM, and SIGHUP request cancellation. Downloads stop, extraction and
relocation workers are joined, and hook process groups are killed and reaped.
An activation transaction already in progress finishes or rolls back before
the lock is released. Ctrl-C exits with status 130; SIGTERM exits with 143.

After a forced kill, surviving installation helpers retain the install lock.
The next operation waits for them, recovers any interrupted activation, and
removes abandoned staging and the recorded unfinished package. Packages already
committed remain installed. Shared `etc` edits made by hooks are not rolled back.
Interrupted downloads restart from the beginning; these guarantees cover process
interruption, not a tested power-loss recovery guarantee.

## Automic Vault

Matching server support lives in the sibling AV checkout. Install and launch
that updated, normally signed AV app once, then rerun this installer to migrate
from hash enrollment. Later bru updates require no AV restart. Older AV
releases and old ad-hoc bru builds fail closed.

The client connects to `com.automicvault.av2.approval`, verifies AV's signing
requirement, and sends `op=authorize`, `tool=bru`, arguments, and
`bru_protocol=1`. Only an authenticated reply with both `ok=true` and
`bru_protocol=1` authorizes the operation.

AV validates the live XPC audit token, root enrollment, real user, effective
package identity, Developer ID signature, and Hardened Runtime. Each supported mutation
requires fresh human Approval through the configured AV approval surface.
Identity and enrollment are rechecked before the reply, and a persisted
Authorization Record is required. This initial integration has no durable
policy or temporary-grant shortcut and gives bru no access to Secret APIs.

Once detection creates `/opt/bru/.state/av-required`, removing or breaking AV
continues to block install, upgrade, uninstall, and service mutations. Read-only
commands remain available; legacy download cleanup runs automatically.

To explicitly disable enforcement for recovery, an administrator can create a
root-owned marker. No `sudo bru` invocation is involved:

```sh
sudo /usr/bin/install -o root -g wheel -m 0644 /dev/null /opt/bru/.state/av-disabled
```

To restore enforcement after repairing or updating AV:

```sh
sudo rm /opt/bru/.state/av-disabled
```

The required marker remains in place. Merely deleting it while AV is installed
causes automatic detection to enable enforcement again.

## Services

`services start` creates a per-user LaunchAgent; `run` loads a service for the
current login session without installing a login LaunchAgent. `stop` unloads
it and removes its LaunchAgent. `restart` stops and starts it.

Each user has independent data, configuration, and logs under
`~/Library/Application Support/bru/services/FORMULA`. Uninstall preserves those
files. Global package records track service dependency reservations for all
users. An upgrade cannot bypass another user's reservation. Stop services that
share dependencies before upgrading them together.

`services upgrade FORMULA` stops your service, upgrades its dependency closure,
and attempts to start it again, including when package installation fails.
Successful dependency installations may remain after a later failure. We do
not roll back database data or promise a safe downgrade after a data migration.
Inspect service logs if a launch succeeds but the process exits.

PostgreSQL initialization and nginx's config/prefix arguments have explicit
adaptations. Other services use the published service definition with writable
paths redirected to their user directory. Formula-specific assumptions can
still fail and need bug reports. Ordinary chmod hook steps currently fail the
sandbox, as do hooks writing shared prefix paths outside the exceptions below. Official core
hooks may edit shared `etc`; those edits are not rolled back on later failure.
The exception does not permit symlink escapes into other protected directories.
Official core `glib` may also create `lib/gio` and `lib/gio/modules`, and
official core `gnupg` may create `var/run`. Neither exception permits writing
directory contents. These paths must not be symlinks; the directories may
remain after a failed install.
Third-party formulae remain unsupported and untrusted.

The `gdk-pixbuf` hook runs its staged executable with staged libraries and
loaders, generating `loaders.cache` inside its keg before activation publishes
the cache. It does not require shared-prefix write access or an active `opt`
link. This adaptation targets the `2.10.0` loader ABI directory.

AV terminology and authority boundaries follow its canonical
[domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md)
and [architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md).

## Renamed installation

Install `bru` fresh into `/opt/bru`; reinstall packages there so their paths are
relocated correctly. This installer does not migrate an earlier installation or
its user-service data. Stop old services before starting replacements, and move
service data deliberately. The matching updated AV app is required because the
Gate Client identity is now `dev.mxcl.bru` and the protocol uses `tool=bru`.

### Package store layout

Bottles use `/opt/bru/pkg/NAME/VERSION`; `opt/NAME` remains the stable internal
link. There is no migration or compatibility alias for the old `Cellar` layout.
For an existing installation, save the output of `bru list`, stop managed services,
and move `/opt/bru` aside as a backup before rerunning `./scripts/install.sh`.
Reinstall the saved formulas so all embedded paths are relocated to `pkg`. Keep
the backup for configuration in `etc`, state in `var`, and AV policy markers in
`.state`; preserve any `av-required` or `av-disabled` marker and its ownership in
the new `.state` directory. Do not restore the old package inventory or links.
User service data remains in the user's Library; recreate service registrations
against the new packages.
