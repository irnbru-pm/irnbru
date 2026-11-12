# Package compatibility

IrnBru installs compatible Homebrew core bottles on Apple Silicon with macOS 27
or later. It does not run Homebrew formula Ruby code, build from source, execute
arbitrary post-install scripts, or start services. Declarative file operations
run inside the unpublished keg; reviewed Node dependency steps have native
adaptations. Unknown operations and paths outside the keg fail closed. Taps, casks, removal and generation cleanup
are not supported.

## Installing and updating

Run as your normal user, without sudo:

```sh
bru plan jq
bru install jq
bru list
bru upgrade jq
```

A plan is a preview. Installation and upgrade resolve a fresh concrete candidate
and its dependencies, prepare it in an isolated job, and request approval in
IrnBru before publication. An unsupported bottle or dependency can make the whole
candidate fail; being listed by Homebrew does not guarantee compatibility.
Installing a new package can also update installed dependencies. Those old/new
generations and link changes appear in the same review; old payloads are retained.

Packages → Refresh reloads inventory and checks for updates. Select a Homebrew
package and choose Upgrade to review it. An already-current upgrade succeeds
without another approval. Old generations are retained. General Homebrew
upgrades are manual; there is no Upgrade All or automatic-update policy for them.

GitHub CLI uses the patched Automic Vault Isotope, not Homebrew's gh bottle.
Manage gh and AWS CLI updates on their tool pages; their versions come from the
app's reviewed catalog. Installing an ordinary bottle grants neither credential
access nor general execution authority. Credential integrations currently cover
gh, AWS CLI, SSH authentication and GPG signing; Blessed Scripts carry explicitly
reviewed capabilities. These are not machine-wide execution controls.

## Files and supplied defaults

Payloads live under `/opt/bru/pkg/<name>/<generation>`. Public links such as
`/opt/bru/bin/jq` select the active generation. Dependency references remain
pinned to their protected generations.

Supplied configuration and data remain **inside the keg only**, under
`etc.example` and `var.example`. IrnBru creates no public links for those
directories and writes nothing into system `/etc` or `/var`. Use the package path
from `bru list` to inspect them. If the tool needs them, review and copy the
required files yourself, preserving any existing configuration.

Relocated runtime references use `/etc` and `/var`. Some tools compute paths at
runtime instead of using relocatable references; others need a formula's setup
hook or writable runtime directories. Such packages may install successfully
but need manual configuration or a compatibility fix. Report the formula,
version, command and error, with credentials removed. Do not make the protected
keg writable as a workaround.

## Node and npm

`bru install node` includes keg-local npm and npx. The reviewed preparation builds
an immutable CA trust snapshot from system and Mozilla certificates. Node and
OpenSSL launchers select their generation's bundle and OpenSSL modules through
`SSL_CERT_FILE` and `OPENSSL_MODULES`, preserving explicit caller overrides.
This required runtime data stays inside the keg, not in system `/etc`.

Use the public commands in `/opt/bru/bin`; directly invoking `runtime/bin` skips
that default TLS setup. Existing installations do not change when system trust
changes; a reviewed package upgrade prepares a new snapshot.

Project-local npm installations are supported. Global npm writes and npm
self-updates cannot modify the protected prefix. There are no npm execution or
installation gates in this increment. Native-addon build compatibility remains
a separate validation target, particularly tools that consume Node's embedded
build configuration instead of relocated headers/configuration files.

## When something fails

- **Helper unavailable:** open `/Applications/IrnBru.app`; use Reconnect in
  General if needed.
- **Installer unavailable or out of date:** open Packages and choose
  Enable / Update Installer. Approve the background item in System Settings if
  requested, then Refresh.
- **Download/update check failed:** check the connection and Refresh again.
  Discovery alone does not install anything.
- **Approval canceled or connection lost:** refresh inventory before retrying.
  A new attempt requires its own concrete review.
- **Timeout:** refresh inventory first; publication may have completed.
- **Tool running:** quit the tool and retry its update. Old generations remain
  available to processes already using them.
- **Signature, receipt, content or ownership validation failed:** stop and report
  the error. Do not bypass checks, change ownership, or re-sign the installed
  payload.

The package store protects against modification by ordinary user processes.
It does not contain a root/kernel compromise or make installed code trustworthy.
After a supported Target receives a credential, it controls that credential in
its memory. See the shared [security model](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md).

## Installation steps and services

Declarative mkdir, touch, copy/move/remove, write and text-replacement steps are
supported without package-name allowlisting. Existence and platform guards are
supported. Globs, symlink operands, permission commands, arbitrary execution and
cross-package/system paths remain unsupported. Supplied configuration stays in
keg-local example directories.

`container` carries an explicit manual lifecycle notice: stop any existing
container services before approving installation or upgrade, then restart them.
IrnBru does not execute Homebrew's service-shutdown script. No shutdown is needed
when nothing is running. Kernel installation is separate:
`container system kernel set --recommended`.

See [ADR 0041](adr/0041-isolated-declarative-installation-steps.md) for the boundary.
