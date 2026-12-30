# Blessed Scripts

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | The IrnBru-signed `bru` runner bundled with the app. |
| Upstream signature | Blessed Scripts is an IrnBru feature. Its signing identity comes from IrnBru. Individual reviewed scripts are bound by their content. |
| Why this integration | The runner and helper bind an execution to the reviewed script and its declared permissions. A shell interpreter’s signature alone identifies the shell, while the script can change independently. |

Use `bru bless`, `bru run`, and `bru unbless` to manage a
[Blessed Script](https://github.com/automic-vault/automic-vault/blob/988aa3a3f9dfd77bcc4fdfb8ff9b453192a4fa04/docs/domain-language.md#blessed-script).
The bundled `av` path remains a compatibility alias for existing callers.

Review a script once, then run its declared tool permissions through IrnBru:

```sh
bru bless ./release.sh
bru run ./release.sh argument
bru unbless ./release.sh
```

An unchanged script returns `already blessed`. After an edit, run `bru bless`
again to review the diff and the complete script. The review lists any
existing launcher endorsements that will carry forward to the new version.

Use `bru bless -e ./release.sh` (or `--endorse-launcher`) when blessing a new or
changed script to endorse the invoking Verified Launcher. A run from an endorsed
Verified Launcher can proceed automatically. A run that grants authority and
has no endorsed launcher in its process chain prompts for approval unless a matching approval window is open.
From that prompt, choose **More → Configure Gate…** to endorse the verified
caller and run, or open the script’s settings. In **Blessed Scripts**, select the
script and use **+** under **Verified Launchers** to endorse a launcher. Select an
endorsed launcher and use **−** to remove its endorsement. To revoke the entire
blessing, choose **Revoke Blessing** in the toolbar.

An endorsement applies to the reviewed script even when its arguments change.
For example, if ChatGPT runs `bru run` through zsh, the endorsement applies
only if you also trust that zsh for ChatGPT. Otherwise, you can allow this run
once or confirm **Always Trust** for the shell. That trust applies across
projects and tools. It does not grant a script endorsement. Two live
[intermediaries](intermediaries.md) before `bru run` always require a fresh
decision for scripts that grant permissions.

## Optional re-exec with bru run

An ordinary Bash script can use IrnBru when it is available on PATH.

```sh
#!/bin/bash

# --- irnbru
# policies:
#   gh: write
#   aws: read-only
#   gpg: sign
# ---

if [ -z "${BRU_RUN:-}" ] && command -v bru >/dev/null 2>&1; then
  exec bru run "$0" "$@"
fi

# Your script follows.
```

`bru run` sets `BRU_RUN=1` in the reviewed interpreter. The legacy `AV_RUN`, `AV_SCRIPT_PATH`, and `AV_SCRIPT_DIR` environment names
remain compatible with existing scripts. `BRU_RUN` prevents recursion; it proves nothing to the helper. Without `bru`, the
script runs normally. If IrnBru denies the run or is unavailable after re-exec, the
script stops. Use explicit `bru run child.sh` for a separately scoped nested script:
the inherited marker otherwise skips the optional guard.

For a script that requires IrnBru, use an absolute, space-free CLI path:

```sh
#!/opt/bru/bin/bru run -- /bin/sh
# --- irnbru
# policies:
#   gh: read-only
# ---
```

Apple’s `/bin/sh`, `/bin/bash`, and `/bin/zsh`, and their IrnBru-installed
counterparts in `/opt/bru/bin`, run the reviewed bytes through an anonymous pipe. `$0` is `/dev/fd/3`; use
`${AV_SCRIPT_PATH:-$0}` when code needs its original location, or `AV_SCRIPT_DIR`
inside IrnBru.

For other interpreters, declare the absolute path to the executable, such as
`#!/opt/bru/bin/python3` or `#!/opt/bru/bin/uv run --script`. Run the file
with `bru run`, or use the runner shebang, for example
`#!/opt/bru/bin/bru run -- /opt/bru/bin/uv`. IrnBru invokes uv with
`run --script`. Other interpreter flags and PATH lookup via `env` are unsupported.

Review and approval show a warning for these interpreters, including IrnBru’s
Python and uv. They receive the original script path. The file can change
after verification, and imported packages or plugins can change after startup.
All such code can exercise the script’s permissions.

`/bin/sh` uses the system-selected Apple shell. Replacing the interpreter with
`exec` (including a shell’s tail-call optimization) ends automatic script authority;
subsequent gated operations require Approval.

## Manifest fields

`policies` maps tool names to permission levels. `secrets` lists the individual entries a script can read, such as `keyring/deploy/production`. A secrets-only manifest is valid.

The `tools` field is reserved for future private tool installation. The runner currently rejects it.

### Supported policies

| Manifest key | Accepted levels | Operation |
| --- | --- | --- |
| `gh` | `read-only`, `local-write`, `write`, `full` | GitHub CLI |
| `aws`, `az`, `gcloud` | `read-only`, `write`, `full` | AWS, Azure and Google Cloud CLIs |
| `cf`, `doctl`, `fly` | `read-only`, `write`, `full` | Cloudflare, DigitalOcean and Fly.io CLIs |
| `firebase`, `hog`, `railway`, `supabase`, `vercel` | `read-only`, `write`, `full` | The corresponding service’s CLI |
| `git-ssh` | `fetch`, `push` | Apple or IrnBru Git using IrnBru’s managed SSH transport |
| `gpg` | `sign` | GPG signing with the selected key, including the default key |
| `ssh-agent` | `authenticate` | SSH authentication with any enrolled key, across destinations |
| `ssh-agent/<UUID>` | `authenticate` | SSH authentication with one enrolled key, across destinations |

Replace `gpg-signing: local-write` with `gpg: sign`. For Git over SSH, replace
`read-only` with `fetch` and `write` with `push`. For SSH keys, use
`authenticate`. For CLI policies, use `write` in place of `trusted`.
Use `policies` and `secrets` under `# --- irnbru`, then run `bru bless` again.
Endorsements from obsolete declarations do not carry over.

For CLI policies, `read-only` grants recognized reads, `local-write` adds local changes,
and `write` adds remote changes. `full` also grants recognized secret disclosure
and elevated AWS credential use. Unknown operations require approval at every level.
Explicit gate denials still apply. To restrict a script to one key, find its `ssh-agent/<UUID>`
by selecting it in **SSH Agent → Selected key and connection**.

### Git over SSH

Turn on **SSH Agent**. A script that
fetches from an SSH remote can declare just the Git operation:

```sh
#!/bin/bash
# --- irnbru
# policies:
#   git-ssh: fetch
# ---
/usr/bin/git fetch origin || exit $?
```

`fetch` covers clone, fetch, pull, ref listing and remote archives.
`push` also covers pushes, including force pushes and ref deletion where the
server permits them. Both levels apply across repositories. For a verified Git operation, the running
script’s grant covers authentication with the selected SSH key. An explicit
Git denial for that launcher and key still blocks the operation. Other SSH connections follow
the ordinary SSH key policy.
When a script declares both `git-ssh` and SSH agent access, the `git-ssh` level still limits which Git
operations the script can perform automatically. A push outside the script’s
level prompts if the launcher and key permit it.

### Empty and inherited policies

Use `# policies: {}` for an empty ceiling: every later gated operation needs
approval. Use `# policies: { inherit: true }` to explicitly retain ordinary
context permissions. Every script needs a manifest. Nested explicit
ceilings intersect; an inner script cannot widen its outer script's permissions.

The one-intermediary limit applies to launcher permissions, including
`inherit: true`. An approved script with `gh: write` can run bash → Python → gh
for a recognized GitHub write. Both interpreters can use the script’s declared
access during that run. This grants neither interpreter permanent trust.
Explicit denials still apply.

A Blessing covers the reviewed script, not its sourced files, commands found via
PATH, or other external inputs. It is not a sandbox. Arguments remain part of the
caller's responsibility. Detached descendants lose the scope when their original
script ancestry is no longer observable. Scripts plus stored metadata must fit
within 1 MiB; there is no mutable-path fallback.

## Reading a user-added secret

Install the [Keyring isotope](../Isotopes/keyring.md) and create an entry with `keyring set deploy production` or the Keyring sidebar page. Declare its exact service and account, then bless the script.

```sh
# --- irnbru
# secrets:
#   - keyring/deploy/production
# ---

DEPLOY_TOKEN=$(/opt/bru/bin/keyring get deploy production) || exit 1
```

The command writes the approved value to stdout. Keep shell tracing disabled while handling it. Scripts that declare a bare secret name can read it using `bru secret NAME`.

## Repeat approvals

With **Remember matching approvals** enabled, simultaneous identical reads
from one command share a prompt. IrnBru checks each caller again before
releasing the credential. Canceling one caller leaves the others pending.

A timed run approval covers the same launcher process, blessing revision, arguments and working directory. A credential approval inside a script also matches the active script processes and blessing revisions. Endorsements remain a separate standing decision.
