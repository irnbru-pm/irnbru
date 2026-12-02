# Node & npm

Install Node with Bru. Update npm as yourself.

```sh
bru i node
npm install -g npm@latest
npm --version
npx --version
```

Use `bru upgrade node` for runtime updates. If Node was already installed when
you updated IrnBru, run this once to switch its existing npm and npx commands
over. Both commands keep using your selected npm as long as its declared Node
version range includes the new runtime. Otherwise they use the npm bundled
with Node.

## Global commands

```sh
npm install -g typescript
export PATH="$PATH:$(npm prefix -g)/bin"
tsc --version
npm uninstall -g typescript
```

The default global prefix is `~/.local/share/irnbru/npm-global`. For an account
whose home is `/Users/alex`, `npm install -g typescript` creates the following paths.

| What | Full example path |
| --- | --- |
| Package directory | `/Users/alex/.local/share/irnbru/npm-global/lib/node_modules/typescript` |
| Shell command | `/Users/alex/.local/share/irnbru/npm-global/bin/tsc` |
| File the command links to | `/Users/alex/.local/share/irnbru/npm-global/lib/node_modules/typescript/bin/tsc` |

Run `npm root -g` to see the package directory for global installs on your Mac.
To find their commands in new shells, add the following line to `~/.zshrc`.
If you configured a different prefix, append its `bin` directory to `PATH`.

```sh
export PATH="$PATH:$HOME/.local/share/irnbru/npm-global/bin"
```

## Switching npm versions

Run the npm self-install as a separate command. For example,
`npm install -g npm@11` selects the newest compatible release npm resolves for
that request. Bru stages the full distribution under `~/.local/share/irnbru/npm`
before switching npm and npx together. Previous distributions stay on disk so
commands already using them can finish.

Use `npm uninstall -g npm` to return to Node’s bundled npm. Your other global
packages stay installed.
