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

Review the package version and published paths in IrnBru. A sandboxed worker
installs the public registry package and its dependencies into a temporary
directory. After approval, the helper copies the reviewed files into a
root-owned directory and publishes the commands. Uninstall also requires
approval. Neither operation needs sudo.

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
Project-local installs continue to use npm directly.

An earlier development build stored globals under
`~/.local/share/irnbru/npm-global`. Run the global install command again for
each package you want Bru to manage machine-wide. Reinstall npm itself with
`npm install -g npm@latest` to approve it for machine-wide use.
