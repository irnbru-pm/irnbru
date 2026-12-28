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

## But doesn’t `gh` use Keychain?

Yep. [GitHub’s own docs][gh-keychain] explain the catch. On macOS the
official `gh` uses `/usr/bin/security` to read your token. Once Keychain
lets `security` read that item without asking, a malicious dependency’s
`postinstall` script running as you can call the same program and **read
your token**.

We [patch `gh`][gh] so our helper keeps your token in a private Keychain
access group. Calling `security` directly won’t get you that token. And if
the script tries `gh auth token` instead, IrnBru checks your disclosure rule.
Permission to list pull requests doesn’t include permission to print the token.

That particular supply chain attack can go suck it.

We protect credentials for [12 other CLIs][other CLIs] too. For example,
we [patch Railway][railway] to keep its login out of its config file and
[give the AWS CLI temporary credentials][aws] through Amazon’s own interface.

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
[gh-keychain]: https://github.com/cli/cli/blob/trunk/docs/macos-keyring.md
[railway]: Docs/Isotopes/railway.md
[aws]: Docs/Isotopes/aws.md
[other CLIs]: Docs/Isotopes/README.md
[compatibility]: Docs/Packages/package-compatibility.md
