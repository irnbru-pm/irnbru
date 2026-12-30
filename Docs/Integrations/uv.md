# uv and Python

Install uv with Bru. If you already have Bru's Homebrew build, run
`bru upgrade uv` to switch to the signed Astral release.

```sh
bru install uv
uv python install 3.12 3.13
uv venv --python 3.13
```

Bru asks for approval for each new interpreter. Check the exact patch,
Astral build and install path in the review. Each approved Python is
read-only for ordinary users and available to everyone on the Mac.
Repeat the command to reuse the same build. Project environments, caches
and packages stay writable by you.

Use plain stable CPython versions such as `3.13` or `3.13.18`. Bru adds
`python3.13` in the directory printed by `uv python dir --bin` and leaves
unrelated commands alone. Use `uv python install --no-bin 3.13` to skip
the link. Bru keeps its formula Pythons and their dependencies separate.

## Which Python runs?

The Bru launchers for uv and uvx add protected interpreters to uv's system
Python search path, newest first. They respect an explicit
`UV_PYTHON_SEARCH_PATH`. Your shell's PATH stays unchanged. A project
environment or a matching interpreter in uv's own store can take precedence.

**Automatic downloads are user-managed.** If a project needs a missing
interpreter, `uv run`, `uv sync` and `uv venv` can download one to
`~/.local/share/uv/python` by default. Run `uv python dir` to see your
store. `--managed-python` restricts discovery to uv's own installations
and may download a second copy.

Check the interpreter behind your project with

```sh
uv run python -c 'import sys; print(sys.base_prefix)'
```

A protected Python lives under `/opt/bru/pkg/uv-python@…`. To select one
explicitly, use its full path, for example
`uv run --python /opt/bru/opt/uv-python@3.13.18/bin/python3.13 python -V`.

## Updates and removal

Use `bru upgrade uv` for the manager and uvx. Both come from the
[signed vendor catalog](../Packages/package-compatibility.md#vendor-releases). Repeat `uv python install 3.13` to
install the latest stable 3.13 patch known to that release. Existing
environments can still depend on earlier patches. Check `bru list` and
remove a protected version with `bru uninstall uv-python@3.13.18`.
Bru leaves user-owned links in place. If a link now points at a removed
version, reinstall the desired minor to refresh it.

Use `uv python upgrade` and `uv python uninstall` for uv's own store.
The upstream binary also handles installs without a version, nonstandard
builds, options other than `--no-bin`, custom install directories, mirrors
and download policies. Those installs are outside Bru's approval flow.
