# Migrating from Automic Vault

Automic Vault taught us a lot about what we were trying to accomplish.
We started out asking how to keep a GitHub token safe. Then we wanted to
let an agent read pull requests, make it ask before opening one and never
let it print the token. All three commands use the same secret.

That brought us to a question we couldn’t answer with a vault alone.
If a package’s install script can replace `gh`, how do we know what
`gh pr list` will actually do?

We realized that to control execution at that level of detail across the
open source ecosystem, we had to secure the packaging layer. IrnBru
protects the tools it installs from being overwritten by processes running
as you. For tools like [GitHub CLI](Isotopes/gh.md), we also patch the
tool itself so IrnBru can tell which operation an app is asking to perform.

That’s how we went from building a secrets manager to building a package
manager. Keeping secrets private still matters. What matters most to us
is giving you a say in what software can do with them.

## Move one tool at a time

IrnBru keeps its credentials and rules separate from Automic Vault’s.
You can leave Vault installed while you sign in and set up your rules
again in IrnBru.

Start with [IrnBru’s setup instructions](../README.md#try-it). For GitHub,
clear any `GH_TOKEN` or `GITHUB_TOKEN` overrides in your shell before you
sign in. Then check which copy of `gh` you’re using.

```console
$ bru install gh
$ command -v gh
/opt/bru/bin/gh
```

If the path differs, put `/opt/bru/bin` first in your `PATH` and check again.
Once the path matches, sign in with that copy.

```sh
gh auth login
gh auth status
```

In IrnBru, open **GitHub CLI** and choose what your agent can do.
Try asking it to list pull requests in a GitHub repository. Running the
same command yourself tests your terminal’s rules, which can be different.

For your next tool, check the [CLI guides](Isotopes/README.md) for sign-in
instructions and the operations IrnBru can control.
