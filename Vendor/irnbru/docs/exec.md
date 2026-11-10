# Execution environments

`bru exec` (abbreviated `bru e`) prepare official core bottles and run a command as the
invoking administrator. The process inherits the terminal, working directory,
stdin/stdout/stderr, arguments, and environment. Its exit status and signals are
those of the command; failure to execute returns 127 for a missing executable
and 126 for other execution errors. As with other bru operations, root is refused.

```sh
bru e jq -n '2 + 2'
bru e rg TODO .
bru exec +node npm --version
bru e +openssl@3 -- /usr/bin/make
bru e -- ./my-script
```

Invoking the binary through a symlink or under the name `brx` or `brux` implies
`exec`: `brx ls -l` runs the `ls` executable, while `bru ls` lists packages.
Detection uses the invocation basename, so symlinks retain this behavior. Keep
symlinks pointing to the installed signed entrypoint to preserve its setuid and
AV enrollment requirements.

Leading `+FORMULA` arguments are optional and name Homebrew core formulae. A bare
command is resolved through Homebrew's official `internal/executables.txt` index,
cached for one day under `/opt/bru/var/cache/bru`. Explicit providers take priority;
otherwise, like `brew exec`, an installed provider wins, then the first provider
in database order. Use `+FORMULA` to select a particular provider. Versioned core
formula names such as `+python@3.13` work; arbitrary version constraints do not.

`--` disables inference and searches the resulting PATH; a command containing
`/` also skips inference. Arguments after the command are passed literally,
including non-UTF-8 arguments. There is no shell evaluation. At least one command
is required; this command does not print shell activation code.

Installed packages and their stored dependency metadata are reused. Missing
packages are downloaded, verified, relocated, and processed by the usual confined
hook worker. AV approves the concrete missing-package installation using its
existing install operation. Running already prepared packages needs no AV Approval;
this feature does not add an arbitrary-command Execution Gate to AV.

Exec-only packages receive `/opt/bru/opt/NAME` links required by Homebrew bottles.
They receive no public links in shared `bin`, `sbin`, `lib`, `include`, `share`, or
`etc`. Core hooks retain their established permission to edit shared `etc`.
An already public package stays public. `bru install FORMULA` promotes an exec-only
package and its dependencies transactionally; link conflicts leave existing
commands intact. `bru upgrade` preserves whether packages are public or exec-only.
All packages appear in `bru list`, can be upgraded explicitly, and can be removed
with `bru uninstall`, subject to dependency and managed-service protections.

The environment prepends existing directories from requested packages and their
runtime dependencies to PATH, MANPATH, PKG_CONFIG_PATH, LIBRARY_PATH,
LD_LIBRARY_PATH, DYLD_FALLBACK_LIBRARY_PATH, CPATH, XDG_DATA_DIRS, ACLOCAL_PATH,
and CMAKE_PREFIX_PATH. Requested packages precede dependencies. Existing user
values remain after those entries. A keg-local CA bundle supplies SSL_CERT_FILE
only if the caller has not set it. This follows pkgx's directory-based environment
composition; Homebrew does not supply pkgx pantry runtime-environment recipes.

Caller environment values are captured before privileged sanitization and never
used for downloads, hooks, or package management. UID and GID are dropped before
executing arbitrary code. The package lock is released before execution. Extra
inherited file descriptors are closed by bru's normal startup sanitization, and
macOS may remove loader variables before starting a setuid binary.

There is one installed version per formula, shared with normal installations.
This is not per-project version isolation or a sandbox for the launched command.
Running commands do not reserve packages against concurrent uninstall or upgrade.
Some bottles need additional environment/configuration adaptations; report those
failures rather than assuming every core executable is compatible.

References: [Homebrew exec](https://github.com/Homebrew/brew/blob/main/Library/Homebrew/cmd/exec.sh),
[Homebrew executable index](https://github.com/Homebrew/brew/blob/main/Library/Homebrew/utils/executables.sh),
and [pkgx environment composition](https://github.com/pkgxdev/pkgx/blob/main/crates/lib/src/env.rs).
