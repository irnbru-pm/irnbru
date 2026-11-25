# Irn Scripts

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | The IrnBru-signed `bru` runner bundled with the app. |
| Upstream signature | Irn Scripts is an IrnBru feature. Its signing identity comes from IrnBru. Individual reviewed scripts are bound by their content. |
| Why this integration | The runner and helper bind an execution to the reviewed script and its declared permissions. A shell interpreter’s signature alone identifies the shell, while the script can change independently. |

Irn Scripts is IrnBru’s product name for the canonical
[Blessed Script](../../av/docs/domain-language.md#blessed-script) concept.
Internal `ScriptBlessing` / `BlessedScript` names, stored records, and manifest
keys retain their names. Use `bru bless`, `bru run`, and `bru unbless`.
The bundled `av` path remains a compatibility alias for existing callers.

Review a script once, then run its declared tool permissions through IrnBru:

```sh
export PATH="$HOME/src/irnbru/build/bin:$PATH"   # development build; leaves AV4 installed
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
has no endorsed launcher in its process chain prompts for **Allow Once**.
From that prompt, choose **More → Configure Gate…** to endorse the verified
caller and run, or open the script’s settings. In **Irn Scripts**, select the
script and choose **Add Verified Launcher…** or **Revoke Blessing…**.

## Optional re-exec with bru run

An ordinary Bash script can use IrnBru when it is available on PATH.

```sh
#!/bin/bash

# --- irnbru
# policies:
#   gh: write
#   aws: read-only
#   gpg-signing: local-write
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
#!/Users/mxcl/src/irnbru/build/bin/bru run -- /bin/sh
# --- irnbru
# policies:
#   gh: read-only
# ---
```

The first implementation supports `/bin/sh`, `/bin/bash`, and `/bin/zsh`. It runs
verified bytes through an anonymous pipe. `$0` is `/dev/fd/3`; use
`${AV_SCRIPT_PATH:-$0}` when code needs its original location, or `AV_SCRIPT_DIR`
inside IrnBru. The declared interpreter cannot have additional shebang arguments.
`/bin/sh` uses the system-selected Apple shell. Replacing the interpreter with
`exec` (including a shell’s tail-call optimization) ends automatic script authority;
subsequent gated operations require Approval.

## Manifest fields

`policies` maps tool names to permission levels. `secrets` lists the individual names a script can read with `bru secret NAME`. A secrets-only manifest is valid. Older scripts using `capabilities` retain their existing permissions and Blessings.

The `tools` field is reserved for future private tool installation. The runner currently rejects it.

Supported policies:

| Gate | Levels |
| --- | --- |
| `gh` | `read-only`, `local-write`, `write`, `full` |
| `aws` | `read-only`, `write`, `full` |
| `gpg-signing` | `local-write` |
| `ssh-agent/<UUID>` | `trusted` (or `write`), exact key only |

The SSH page shows the selected key’s capability gate under **Public key and connection**.

`write` excludes Secret Disclosure; `full` includes recognized Secret Disclosure
(and elevated AWS credential use). Unknown operations always require approval.
Explicit gate denials still apply. SSH authority does not restrict destinations.

Use `# policies: {}` for an empty ceiling: every later gated operation needs
approval. Use `# policies: { inherit: true }` to explicitly retain ordinary
context permissions. Every script needs a manifest. Nested explicit
ceilings intersect; an inner script cannot widen its outer script's permissions.

A Blessing covers the reviewed script, not its sourced files, commands found via
PATH, or other external inputs. It is not a sandbox. Arguments remain part of the
caller's responsibility. Detached descendants lose the scope when their original
script ancestry is no longer observable. Scripts plus stored metadata must fit
within 1 MiB; there is no mutable-path fallback.

## Reading a user-added secret

In **Secrets**, click **+**, enter a name such as `APPLE_PASSWORD`, and save its
value. List the exact name under `secrets` and bless the script again.

```sh
# --- irnbru
# policies:
#   gh: write
# secrets:
#   - APPLE_PASSWORD
# ---

APPLE_PASSWORD=$(bru secret APPLE_PASSWORD)
```

The command writes the value to standard output. Capture it in the script and
keep shell tracing disabled while handling it. The helper checks the running
script and its capability ceiling on each read. Setting `BRU_RUN` manually
grants no access. A script run without IrnBru can accept a caller-supplied
environment variable instead.
