# One decision per authentication command

## GitHub verification

Tested [the helper change](https://github.com/irnbru-pm/irnbru/commit/ed0e340478d66aa6fbcf65d6cec76067d2830885)
in an empty disposable Tart guest with the signed `gh` builds
`v2.103.3-irnbru.5` and `v2.108.0-irnbru.1`. Both passed.

- Real CLI over XPC with synthetic accounts. Switching accounts, logging
  out the active account with one successor, and logging out the last
  account each required one decision. The grant disappeared after each
  sequence. The Keychain ended empty. The newer CLI warned about external
  Git helper cleanup and token revocation. Neither was verified.
- Signed clients suspended before execution. Replayed login, refresh,
  renewable token replacement, switch and logout against the real helper
  and Keychain. Verified denial, revocation, disabled reuse, a second
  process, an outside write and a substituted default copy. Browser OAuth,
  provider revocation and a live account were outside this test.
- For reproduction follow the [guest setup](vault-rc1.md#reproduction)
  with the matching root-owned generation and public link at
  `/opt/bru/bin/gh`. Append `--gh-auth` after `--disposable-guest`.
  Require `ALL PASSED` and exit zero. Repeat with the other generation.

See [GitHub approval behavior](../Isotopes/gh.md#what-approval-covers).
Each exchange still receives its own execution, policy and credential
checks. The helper remembers only the reviewed sequence for that
invocation. A normal write grant cannot authorize a credential replacement.

## Six cloud CLIs verified in Tart

[Helper change](https://github.com/irnbru-pm/irnbru/commit/285c2550) and
[command guide](../Isotopes/README.md#one-approval-per-sign-in-or-sign-out).
The following checks used synthetic sessions in a disposable macOS 27.2
guest. No live provider sign-in, browser OAuth or remote revocation was
verified.

- The signed helper replayed eight sequences for each of the six pinned
  CLIs with real signed processes suspended. All 48 cases passed. Fresh
  login, replacement and removal took one approval. Denial, outside changes,
  ending the grant, the opposite mutation and disabled reuse were checked
  separately. Replays exercise the gate and Keychain directly, bypassing
  the provider and wire-format validation.
- With networking blocked, actual CLI commands went through XPC. Each
  produced one review. DigitalOcean context removal and Railway, Supabase
  and Vercel logout completed and cleared their synthetic records.
  Railway reloaded its empty slot after deleting it. The helper allows
  one verification read matching the exact result of its own change.
- Cloudflare attempted network access before local deletion. The command
  failed offline and the record stayed byte-for-byte intact. Google Cloud
  reached the revoke prompt. Denial stopped the command, which the SDK
  reported as a RuntimeError. Successful deletion for these two tools
  was exercised only by replay.

To reproduce, use a disposable logged-in Tart guest with empty stores
and active signed installations matching the six release pins. Follow
the [signed probe setup](vault-rc1.md#reproduction) and append
`--session-auth` or `--session-xpc` after `--disposable-guest`.
The latter needs MachServices `dev.mxcl.irnbru.<tool>-approval` for
`doctl`, `railway`, `supabase`, `cf`, `gcloud` and `vercel`. Require
`ALL PASSED` and exit zero for each mode. Discard the guest afterwards.

## Original review of remaining Isotopes

Source review against the [release pins](../../Isotopes) at the commit above.
These are potential extra prompts. Actual counts depend on existing records,
launcher policy and provider responses. Only GitHub was exercised in Tart
for this review. Paths below are relative to the pinned forks unless linked.

### Implemented after the review

The doctl command handlers explicitly read the previous value before
making one change, and the context is visible to the helper.

| Tool | Commands to exercise | Evidence and limit for one approval |
| --- | --- | --- |
| DigitalOcean | `doctl auth init`, `auth login`, `auth remove` | `commands/auth.go` and `commands/auth_login.go` read before saving or deleting. Restrict to the named context. |
| Google Cloud | `gcloud auth login`, `auth revoke ACCOUNT` | [Store and Remove](../../Isotopes/gcloud/isotope/av_store.py) load the original if needed. Bind one account, project and billing project. Exclude bulk revoke. |
| Cloudflare | `cf auth login`, `auth logout` | `packages/cli/isotope/storage.ts` calls read before change. Preserve profile, account, zone and operation checks. |
| Railway | `railway login`, `logout` | `src/config.rs` loads the user record, then exchanges the original for a save or delete. Only authorize that session. |
| Supabase | `supabase login`, `logout` | `apps/cli/src/auth/irnbru.ts` reads before the first write. Restrict to the managed profile. |
| Vercel | `vercel login`, `logout` | `packages/cli-auth/credentials-store.ts` and `irnbru.ts` read before writing. Bind the global configuration directory. |

### Narrower or shared records

| Tool | Commands to exercise | Boundary |
| --- | --- | --- |
| Fly.io | `flyctl auth logout` | `internal/irnbru/store.go` requires loaded state for deletion. Login and signup can save directly. Legacy app removal is a distinct delete. |
| PostHog | `hog auth login`, `auth add`, `auth logout` | `src/posthog/credential-store/irnbru.ts` reads before writing. Review Cloud origin, project and requested scopes. A separate `--wait` invocation needs its own decision. Exclude `logout --all`. |
| Azure | `az login`, `logout`, `account clear` | `isotope/store.py` loads and rewrites a shared MSAL cache. Show the full cache scope and distinguish removing one user from clearing all tenants. |
| Firebase | `firebase login`, `login:add`, `login:use`, `logout` | `src/configstore.ts` merges updates into one record holding the default and additional accounts. Verify the changed fields and unaffected accounts before grouping writes. |
| AWS | Console and SSO login/logout | [AWSService](../../Sources/IrnBruHelper/AWSService.swift) handles session changes within the authorized action. No separate CLI save/delete pair found for these paths. |
| Keyring | `keyring get`, `set`, `del` | `isotope/bootstrap.py` issues a single request per backend operation. No bundled authentication workflow found. |

For each candidate test fresh and existing logins, refusal, revocation,
changed originals and a second process. Preserve the helper’s comparison
with the original record at write time. Keep background token rotation
during ordinary commands separate from explicit sign-in consent. No new
access level or general permission to save or delete credentials is needed.
