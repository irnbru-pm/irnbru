# irnbru

Homebrew bottles, protected from direct modification by your user.

`bru` installs official Homebrew core bottles in `/opt/bru`. A dedicated
`irnbru` account owns the packages. macOS administrators request changes through
`bru`; installed programs run as their invoking user.

```sh
./scripts/install.sh
/opt/bru/bin/bru install jq
/opt/bru/bin/jq -n '2 + 2'
```

The local installer builds from this checkout, asks `sudo` to create the account
and install the executables, and adds `/opt/bru/bin` to `/etc/paths.d/bru`.
Open a new login shell to use the updated PATH. Rerun the script to update `bru`.
This script is for local development, not piping from curl.

```sh
bru upgrade
bru install --reinstall libarchive
bru list
bru outdated
bru uninstall jq
bru services start postgresql@18
bru services list
bru services upgrade postgresql@18
bru services stop postgresql@18
```

`bru list` shows explicitly installed formulas. Use `bru list --all` to include
dependencies and packages installed by `exec`. For installs predating this tracking,
bru infers explicit installs from linked packages with no dependents. Re-running
`bru install FORMULA` marks an existing dependency as explicit.

`bru upgrade` and `bru outdated` use Homebrew version and revision ordering;
bottle-only rebuilds are ignored. Use `bru install --reinstall FORMULA` to replace or repair
an installed build. It backs up the old package and restores it on failure,
without requiring dependent packages to be uninstalled. Stop any managed services
using the package first.

Run a command without adding its packages to the shared command path:

```sh
bru e jq -n '2 + 2'
bru exec rg TODO .
bru e +node npm --version
bru e +openssl@3 -- /usr/bin/make
```

`exec` can be abbreviated to `e`. The installer also creates `brx`, so you
can omit the subcommand: `brx jq -n '2 + 2'`. A symlink named `brux` works too.

Install by formula name or executable name:

```sh
bru i rg           # resolves rg to ripgrep
bru i jq
```

Native `i` and `install` try an exact core formula first, then Homebrew's
executable index. Ambiguous executable providers and package-name search results
require a numbered choice in a terminal. Noninteractive callers must supply an
exact formula name when a choice would be needed. All requested names resolve
before installation begins. Browse packages at <https://formulae.brew.sh>.

To paste supported Homebrew commands, opt into compatibility mode:

```sh
alias brew='bru --brew'
brew install --formula homebrew/core/jq
```

A symlink named `brew` pointing to the bru executable selects the same mode.
The installer does not replace Homebrew or create that symlink automatically.
Compatibility mode accepts the existing install, uninstall, upgrade,
list, outdated and service operations, plus `--prefix`.
It accepts `--formula` and fully qualified `homebrew/core/` names. It uses exact
formula lookup, and `list` includes dependencies. Unsupported commands and
options fail explicitly; taps, casks and source builds remain unsupported.
Installs always fetch fresh metadata and clean up downloads
automatically, upgrading outdated dependencies in the requested package graph.
Managed-service holds still apply. Upgrading the requested package itself requires
`bru upgrade`.

Commands accept any unambiguous prefix in both modes: `i` for `install`, `un`
for `uninstall`, `up` for `upgrade`, and `e` for `exec`. Service actions follow
this rule too. Ambiguous prefixes such as `u` fail with the matching commands.
There are no command aliases. We will choose new commands carefully to preserve
established abbreviations.

Bare commands use Homebrew's executable-to-formula index. `+FORMULA` adds packages
to the environment; `--` or an executable path skips command inference. Missing
packages are installed with internal `opt` links only. `bru install FORMULA`
later publishes their usual shared-prefix links without reinstalling them.
Existing installed versions are reused; execution never implicitly upgrades.
See [execution environments](docs/exec.md) for environment and approval behavior.

Official Homebrew core hooks are trusted to edit `/opt/bru/etc`. Their macOS
sandbox also permits writes to their keg and private temporary directory, with
networking disabled. Restrictions elsewhere protect against mistakes. Third-party
formulae remain unsupported and get no shared-write exception. An unsuccessful
hook leaves the previous package version active, but shared `etc` edits may remain. Some formulae will fail these restrictions; report
concrete failures so we can assess adaptations.

Services run under your user account and keep writable state in
`~/Library/Application Support/bru/services/`. Service support is experimental;
report initialization, startup, and upgrade failures. Managed services hold back
package and dependency upgrades until an explicit service upgrade.

Automic Vault integration requires the matching updated AV app. The installer
signs bru with Developer ID; subsequent bru updates need no AV restart.
Detection enables persistent enforcement: an unavailable or incompatible AV
blocks mutations. See [local installation and recovery](docs/local-install.md).

No source builds, casks, third-party taps, or system services. See
[implementation status](docs/implementation-status.md) for tested behavior and
remaining compatibility limits.

```sh
cargo test -p bru -p zb_core
cargo test -p bru --test bottles -- --ignored --nocapture
```

Based on [zerobrew](https://github.com/zerobrewhq/zerobrew), using its Apache-2.0
license option. Original license texts and Homebrew BSD-2-Clause notices remain
in the repository. [UPSTREAM.md](UPSTREAM.md) records the imported revision;
[README.upstream.md](README.upstream.md) preserves the original documentation.
