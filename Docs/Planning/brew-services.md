# Homebrew services support

The initial per-user commands and Services sidebar shipped. See the [compatibility guide](../Packages/package-compatibility.md#formula-services) for current scope. [#63](https://github.com/irnbru-pm/irnbru/issues/63) covers final 1.0 validation and [#62](https://github.com/irnbru-pm/irnbru/issues/62) covers 1.1 extensions.

## December 17, 2026 verification

For [#32](https://github.com/irnbru-pm/irnbru/issues/32), installed the signed IrnBru 0.5.0 disk image from commit `2af4efb5` in a disposable Tart VM running macOS 27.2 (26B123). Verified the app signature and enabled the helper through System Settings. The disk image SHA-256 was `5de11c412edb0129475782c5d91e239549f39c6c52494a9c8a0b5ee7859a155e`.

| Exercise | Observed result |
| --- | --- |
| Install memcached 1.6.47 | Empty inventory became one stopped row. Canceling a run left the service unloaded. The CLI incorrectly described cancellation as an installation cancellation. |
| Session-only run | Localhost set/get worked. After logout the listener disappeared. After login both CLI and sidebar showed stopped with no registration. |
| Promote from the sidebar | `bru --brew services run homebrew/core/memcached` started PID 3760. Start at Login and a repeated CLI start preserved that single PID. After logout and login PID 4140 served cache requests without manual start. |
| Restart and stop | A concurrent stop during restart review was refused. Restart replaced the PID. Two stops left no job or login item. Restart from stopped registered and served the cache again. |
| Occupied port | With a separate memcached on localhost, launchd accepted the job but its process exited with code 71. CLI and sidebar showed failure. After freeing the port, launchd retried and set/get worked. |
| Package lifecycle | Running uninstall was deferred. Upgrade while running and after stop found the same version current. After stop, uninstall removed the package, with no process, plist or service row left. |

This single-account run did not exercise a version change, a second user, a competing Homebrew registration, or all failure injections. The service cancellation wording fix has separate helper test coverage and needs confirmation in the next signed build.

## Command contract

Expose the same implementation through `bru services`, `bru --brew services` and invocation as `brew services`. Keep the existing CLI abbreviations. Give services its own nested parser in Native/bru-cli/src/cli.rs since the generic brew translator rejects options such as `--json`. Preserve core-qualified and versioned formula names. Use the Homebrew table columns, JSON field names, exit behavior and stdout/stderr split. Capture upstream fixtures for the supported commands. [Homebrew services manual](https://docs.brew.sh/Manpage#services-subcommand)

| First release | Observable result |
| --- | --- |
| `services`, `services list [--json]` | Show installed service-capable formulae, including stopped ones, and any stale IrnBru registrations for this user. |
| `services info FORMULA [--json]` | Report login registration, loaded job and process status independently. Surface the last exit status when available. |
| `services run FORMULA` | Load the job for this session. A fresh run leaves no login registration. |
| `services start FORMULA` | Run now and register at login, including promotion from a temporary run. |
| `services restart FORMULA` | Stop if needed, start the installed version and register at login, including from the stopped state. |
| `services stop FORMULA` | Unload and unregister. Wait for shutdown and report timeouts. Repeating a successful stop leaves the service stopped. |

Next add `kill` and `stop --keep` (retain login registration), stop wait options, `--all` with per-service results, `list --debug`, and `cleanup` for proven IrnBru-owned stale entries. Validate environment override files and custom service files separately before offering them. Return a specific unsupported-option or unsupported-scope error for deferred features, including sudo and root-required formulae. Never silently substitute a user agent for a system daemon.

## Services sidebar

Ship **Services** directly below **Packages** in the first release. Wire it into the existing AppKit sidebar in `App.swift` and `ToolNavigation.swift`. Keep the entry visible even when the user has no eligible formulae.

Show one row per canonical formula, including version suffixes. Build the inventory in the helper by combining all installed receipts with supported service definitions (including dependencies and formulae never started) with this user’s IrnBru launchd jobs and login registrations. This includes session-only jobs and stale registrations whose receipt has disappeared. Use this same inventory for the app and CLI.

Show **Formula**, **Status** and **Starts at Login**. A temporary memcached instance should read “Running” and “No”. Offer **Run for This Session**, **Start at Login**, **Restart at Login** and **Stop** where applicable, using the same helper review as the CLI. Show the last exit status for a failed job and explain when a missing installation prevents a start.

Refresh on page selection, after a service action and while the page is visible so CLI operations and process exits appear without reopening it. Preserve the selected formula across refreshes. Distinguish an empty inventory from an unavailable helper.

## Delivery milestones

Land these in order. Milestone 2 is the first usable sidebar. Milestone 4 is the first release candidate.

| Milestone | Work | Acceptance test |
| --- | --- | --- |
| 1. Record eligibility | Carry the parsed service definition through bottle resolution, preparation verification and publication. Use fixtures for memcached, a formula without a service, and an unsupported service field. | After install, the protected receipt identifies which formula can run as a user service offline. A changed descriptor fails publication verification. |
| 2. Ship read-only inventory to both clients | Give the helper one inventory query. Expose it through the app’s EngineService management connection and the CLI’s PackageService connection. Wire up the Services table, CLI list and info. | With two eligible formulae installed and only one running, the sidebar and CLI each show exactly two rows with matching status. Refresh preserves selection. Disconnecting the helper shows that status is unavailable. |
| 3. Control a service from either client | Implement run, start, restart and stop once in the helper. Route the selected table row and parsed CLI command to that operation. Refresh both views from observed state after success, cancellation or failure. | Run memcached from the CLI, enable login from the app, then stop it from the CLI. The same sidebar row moves through running temporarily, running at login and stopped. A canceled operation preserves its previous state. |
| 4. Verify the package lifecycle and ship | Exercise the signed app, helper and CLI in disposable login accounts. Run the release checks below and publish the verified compatibility scope. | A temporary run ends at logout. A registered job returns at login. Upgrade and uninstall handle running or stale jobs and preserve service data. |

For the sidebar, identify rows by canonical formula name, including any version suffix. Keep the runtime status, login registration and available actions as separate fields in the helper’s response. This lets the view offer **Start at Login** for a session-only job and **Stop** for a managed job whose package has disappeared. When the helper is unreachable, disable actions until a fresh inventory arrives.

## Implementation details

1. **Carry the service definition with the installed bottle.** Extend the existing core JSON resolution, approved bottle plan, prepared manifest and protected receipt with a typed macOS service descriptor and its supported/unsupported disposition. Bind it to the same metadata digest, version and bottle reviewed for publication. Service commands read installed receipts offline. An older receipt can gain a descriptor through ordinary package installation or upgrade. An unsupported service stanza can explain a start failure without blocking an otherwise valid install. Keep the existing preparation checks for required install hooks. [Bottle approval design](../ADR/0048-approve-resolved-bottles-before-preparation.md)
2. **Translate the smallest real stanza.** Start with memcached’s literal argv, immediate run type, always-keep-alive and prefix working directory. Resolve recognized Homebrew placeholders structurally. Select the executable from the verified installed keg and serialize argv directly as plist strings. Report the offending field for unimplemented schedules, sockets, custom names, root requirements or keep-alive conditions. Add fixture coverage before accepting each form. [Memcached formula JSON](https://formulae.brew.sh/api/formula/memcached.json)
3. **Manage jobs in the signed-in user’s helper.** Add typed requests to PackageService and its Objective-C CLI bridge. Accept a verb and formula identity. The helper derives the uid, label, paths and descriptor from local state and shows the existing style of review for mutations, including whether the job will start at login. Inspection needs no approval. Use a dedicated IrnBru label per canonical formula and serialize mutations per user and label. Keep the app helper’s own LaunchAgent and root installer registration independent. User LaunchAgents remain user-editable, so package-store integrity cannot establish integrity of all jobs in the user’s session.
4. **Reconcile launchd and disk after each mutation.** Implement a small backend for bootstrap, bootout and inspection in the user’s GUI domain. Keep session plists outside the login directory. Verify label and file ownership before replacement or deletion. Distinguish an unloaded job, a registered job, a live PID and a crash loop. Handle repeat calls, missing GUI sessions, disabled jobs, login-file write failures and interruptions between file changes and launchctl. On partial failure report the observed state and make retry converge. List and cleanup must leave unrelated LaunchAgents and Homebrew registrations alone.
5. **Respect package lifecycle and shared installation.** Confirm upgrades that replace a running generation. Require the service to stop before uninstall and let the user explicitly restart it after an upgrade. Test stopped-but-registered and logged-out users separately. Bind login registrations to a concrete installed generation so another user’s package change cannot silently select a replacement executable. A stale registration must be detectable and removable even after the receipt disappears. Verify behavior on removal and reinstall at the same version before shipping. Preserve service data and configuration on stop, cleanup and uninstall. [Package layout and uninstall behavior](../Packages/package-compatibility.md)
6. **Add writable-state support with a real workload.** Redis needs a working directory and log paths. PostgreSQL also needs initialization, a versioned data directory, environment and a shutdown timeout. Specify per-user data and log locations and verify daemon configuration, CLI clients, backup tools and upgrades all agree. Prefix substitution alone cannot make the existing root-owned configuration or shared runtime paths suitable for multiple users. Coordinate with the existing post-install work before claiming support for either database. [Redis descriptor](https://formulae.brew.sh/api/formula/redis.json) · [PostgreSQL descriptor](https://formulae.brew.sh/api/formula/postgresql@17.json) · [Post-install compatibility](../Packages/package-compatibility.md#homebrew-core-post-install-audit)

## Release checks

- Open Services after installing memcached but before its first start. Verify it appears once as stopped. Run it from the CLI and verify the same row changes to running with login disabled. Promote it to start at login from the app, confirm registration with CLI info, then stop it and verify the eligible row remains. Cover versioned names, stale registrations, empty inventory and helper disconnection.
- Golden CLI cases cover all three invocation forms, help, malformed arguments, unsupported fields and flags, table and JSON output, and an unavailable helper. Fixture-based tests exercise state transitions and inject failures between each disk and launchd operation.
- In a disposable signed-in macOS account, install memcached through the signed release path. Exercise run, start, restart and stop. Verify a cache set/get over localhost, check for a single PID after promotion and repeated start, and test persistence by logging out and back in after both run and start.
- Repeat with stock Homebrew installed and with a second login account. Verify isolation of labels, registrations and cleanup. Report a port collision as a failed service with actionable status. Check canceled approval, a helper restart, concurrent start/stop and a failed bootstrap.
- Exercise upgrade and uninstall while running and after stop, including a stale login plist in a logged-out account. Keep the package compatibility guide’s current service limitation until these checks pass. Document the supported verbs, formula fields and user scope with the first release.

System-wide boot services would add a new privileged operation. Plan those separately with a concrete service account, approved executable and writable-path ownership model before exposing sudo compatibility.
