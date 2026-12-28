# IrnBru

Homebrew, rebuilt for agents.

> When I created Homebrew *you* were the only intelligence using it.

I want my coding agent to read my pull requests. I’d like it to ask before
opening one. And why on earth would it need to *print* my GitHub token?

With IrnBru you can give the same agent three different answers.

```console
$ gh pr list      # go ahead
$ gh pr create    # ask me
$ gh auth token   # absolutely not
```

You set the rules per app and per tool. We patch [`gh`][gh] and [other CLIs]
to protect your secrets. Works even if your agent didn’t read `AGENTS.md`.

## Try it

**[Download IrnBru](https://github.com/irnbru-pm/irnbru/releases/latest)** · Release candidate · Apple silicon · macOS 27+

Drag IrnBru to Applications and open it.

> [!TIP]
> Keeping Homebrew? Skip migration or uncheck **Uninstall migrated packages
> with brew rm**. Put `/opt/bru/bin` first in your `PATH`.

Open a **new shell**.

```console
$ bru doctor
$ bru install gh
$ command -v gh
/opt/bru/bin/gh
$ gh auth login
# ^^ sign in with this copy of gh
```

Keep IrnBru running in the menu bar. In **GitHub CLI**, choose what your
agent can do. Your Terminal can have different rules.

> [!IMPORTANT]
> IrnBru protects the login you just created. A token you’ve exported as
> `GH_TOKEN` or `GITHUB_TOKEN` is still available to anything you launch
> from that shell.
>
> A project’s [`npm install`](Docs/Integrations/node.md#project-local-installs)
> can run dependency scripts as you, whether you start it in Terminal or ask
> an agent to run it. A script can inherit the launcher’s permissions through
> a trusted shell.

## Why replace `brew`?

If I can overwrite `node`, so can anything running as me.
Including that `postinstall` script neither of us read.

```console
$ bru install node
# ^^ review the install in IrnBru, approve with Touch ID
$ stat -Lf '%Su %N' /opt/bru/bin/node
root /opt/bru/bin/node

$ npm install --global typescript
# ^^ same deal
```

IrnBru uses Homebrew’s prebuilt packages and dependencies. A sandboxed worker
prepares them. A restricted macOS helper installs the approved files as
root so a process running as you can’t overwrite them. No `sudo`.

> [!TIP]
> We also patch tools like [`gh`][gh-keychain],
> [`flyctl`](Docs/Isotopes/fly.md), [`aws`](Docs/Isotopes/aws.md), etc. so they
> stop storing credentials in *plaintext files* or with misconfigured Keychain
> profiles—it is unnervingly common for CLIs to store their keys in the keychain
> but allow *anything* to just ask for them—**we patch that too**.

The tradeoff? No building Homebrew formulae from source, limited cask
support and [some packages won’t install][compatibility].

## What else?

[How IrnBru works](Docs/how-it-works.md) · [All docs](Docs/README.md)

- [Let an agent pull over SSH but ask before pushing](Docs/Integrations/ssh-agent.md)
- [Sign commits and tags with GPG](Docs/Integrations/gpg-signing.md)
- [Decide how often IrnBru asks](Docs/Integrations/verified-launchers.md#approval-windows)
- [Preapprove a script until someone edits it](Docs/Integrations/blessed-scripts.md)
- [Give the AWS CLI temporary credentials](Docs/Isotopes/aws.md)
- [Manage global installs](Docs/how-it-works.md#what-about-global-installs)
- [Migrating from Automic Vault](Docs/migrating-from-automic-vault.md)

`bru --help` · [Package compatibility][compatibility] · [Development](Docs/development.md) · [Sponsor](https://github.com/sponsors/mxcl)

## License

[Apache-2.0](LICENSE) · [Third-party software](Docs/provenance.md)

> [!IMPORTANT]
> THERE IS NO CRYPTOCURRENCY OR TOKEN. IF YOU SEE ONE IT IS A SCAM.

[gh]: Docs/Isotopes/gh.md
[gh-keychain]: Docs/Isotopes/gh.md#why-we-patch-gh
[other CLIs]: Docs/Isotopes/README.md
[compatibility]: Docs/Packages/package-compatibility.md
