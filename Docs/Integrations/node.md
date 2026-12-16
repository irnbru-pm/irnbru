# Node & npm

Install Node with Bru. Update npm from your normal shell.

```sh
bru i node
npm install -g npm@latest
npm --version
npx --version
```

If the requested version matches the npm that Bru currently runs, the command
prints “already current” and exits. For a version change, IrnBru opens an
approval window showing the prepared npm version. Approving
selects it for everyone using `/opt/bru/bin/npm` and `/opt/bru/bin/npx`.
Canceling leaves both commands on their previous version.

Use `bru upgrade node` for runtime updates. Both launchers keep using the
separately installed npm while its declared Node version range includes the new
runtime. Otherwise they use Node’s bundled npm. To explicitly return to the
bundle, run `npm uninstall -g npm` and approve removal.

## Global commands

```sh
npm install -g typescript
tsc --version
npm uninstall -g typescript
```

Bru runs npm under a dedicated, unprivileged preparation account. The worker
starts with a clean environment and a temporary home. Its sandbox confines
filesystem writes to the job directory (apart from `/dev/null`). npm uses
`--ignore-scripts` for the package and its dependencies. A compromised
dependency therefore cannot use a `postinstall` hook to read your credentials,
edit your shell startup files, or replace another global command during install.

Review the resolved version and proposed command paths in IrnBru. Only after
approval does the helper copy the reviewed files into the root-owned store and
install the commands. Uninstall also requires approval. Neither operation needs
sudo. When you later run an approved CLI, it runs with your user permissions.

| TypeScript example | Full path |
| --- | --- |
| Package | `/opt/bru/lib/node_modules/typescript` |
| Command | `/opt/bru/bin/tsc` |
| Command script inside the package | `/opt/bru/lib/node_modules/typescript/bin/tsc` |

The package and command paths above are links into Bru’s root-owned store.
Run `readlink /opt/bru/lib/node_modules/typescript` to see the exact directory
for the installed version.

Named public registry packages, scoped names, tags and version ranges are
supported. Global preparation disables lifecycle scripts, so packages that
require an install script to build or download their CLI may be unusable.

## Project-local installs

A local `npm install` runs npm directly. Its lifecycle scripts can run
commands as you. Starting npm opens no credential prompt. If a script calls
a managed tool such as `gh`, IrnBru evaluates the credential request when it
arrives. With shell intermediaries disabled, a lifecycle shell blocks
inheritance of the parent application’s standing rule. An explicit timed
approval through an unendorsed chain applies only while those same processes
are running. A new npm process cannot reuse that window.

IrnBru does not yet verify the npm entry script as a distinct nested launcher.
A verified Node executable alone does not identify which script it runs.

An earlier development build stored globals under
`~/.local/share/irnbru/npm-global`. Run the global install command again for
each package you want Bru to manage machine-wide. Reinstall npm itself with
`npm install -g npm@latest` to approve it for machine-wide use.
