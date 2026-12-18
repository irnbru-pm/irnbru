# 0057. Remember matching approvals for a configurable interval

Several commands in one task may need the same credential. A human can
authorize reuse for matching requests from the same live launcher. The
authenticated helper stores this default-on preference locally.

Only a human approval followed by successful fulfillment opens a window.
General settings offers 1, 2, 5 and 10 minutes. Five minutes is the default.
The previous two minutes often elapsed while the user and an agent discussed
related GitHub operations. Five minutes covers pauses of up to three extra
minutes. The same caller can also reuse a grant during those extra minutes,
including for another write or signature within scope. Users who prefer
shorter access can select one or two minutes or turn off reuse.

Changing the duration or disabling reuse closes all grants immediately.
A pending review cannot open a grant under a changed preference. An unanswered
prompt has no decision deadline.

Each successful use resets the full selected idle interval on a
continuous clock that includes sleep. Failed requests and approvals from
standing policy do not renew it.
A completion cannot revive an expired or closed window. Each subsequent request
still goes through classification, denial checks and live execution validation.

Match all of the following:

- The same live Verified Launcher in the original ancestry, including signing
  requirement, runtime posture, PID, PID version and process start time.
- The same gate, gate policy revision, machine authentication revision and
  launcher settings revision.
- The same request classification, credential key and credential revision when
  available. AWS also binds the resolved profile chain. Google Cloud binds the
  project and billing project, and Cloudflare binds the account and zone.
- The same Codex task or Claude session when present. Requests without either
  label can match each other. Ambiguous, malformed or unreadable task evidence
  makes the request ineligible.

A verified, hardened launcher with library validation disabled can receive a
window by explicit choice even when its standing policy requires library
validation. Code loaded into the process could exercise that temporary
authority. The window leaves standing policy intact. Missing hardened runtime,
unsafe entitlements and failures to verify the launcher remain ineligible.

For credential requests across an unendorsed intermediary, the user must
explicitly choose a timed approval. Bind it to the outermost verified parent
application and the ordered route to that application. Keep the full process
chain for validation of each individual request. A temporary approval never
grants the intermediary standing launcher permissions.

For GPG signing and managed Git over SSH, record each Git process that
passes the ancestry check as a verified Git step. Match its executable path,
user ID, audit session and position in the route. A new invocation must
independently pass the same check. Adding, removing or reordering steps
changes the route. A process named `git` alone does not qualify. If a signing
request would bind an unverified Git process, offer only one-time approval.

Bind every other intermediary to its live execution. A restart or exec breaks
the match even at the same path. Remove the window from the menu when the
launcher or any required live execution ends or changes. The exit of a
verified Git step leaves the window available for the next matching request.

Apply this rule to every approval except package installation and upgrade.
Detached attribution cannot open or reuse a window. Each request still has to
pass the gate’s denial checks. Additional matching rules depend on the operation.

- SSH binds the enrolled key. The managed Git transport also binds the destination,
  repository and service, so a read window covers another fetch from that same
  repository. Ordinary SSH always offers a one-time choice alongside any eligible
  timed approval. A timed approval covers the same key across SSH commands and
  hosts for the same verified launcher process and task. Requests without a task
  label can share a window with other unlabeled requests from that process.
  The agent protocol does not independently attest the remote destination.
  Established connections can outlive the window.
- GPG binds the signing key and configuration generation. Each signature covers
  its own payload. The window can authorize signing a different payload.
- Credential use, save and delete have distinct windows. Unknown classifications cannot open a timed launcher window. An exact repeat within the [same command](../Planning/vault-process-decisions.md) can reuse its decision.
  Elevated requests bind the executable path and arguments. Script-scoped credential
  requests also bind the script processes and blessing revisions.
- Script execution binds the reviewed blessing, arguments and working directory.
  Blessing, endorsement and revocation bind their specific change and prior
  revision. Changes to script contents or endorsements require a matching review.
- Package removal binds the installer’s reviewed removal plan, including installed
  generations and state. Each execution still requires the installer’s job-specific
  approval digest.

Users can end a window or close all windows immediately by disabling the
setting. Windows live in helper memory and expire on launcher exit or helper
restart. A timed denial expires two minutes after issuance, even if requests
keep matching it.

A separate decision can cover repeated credential reads within one live
command. With reuse enabled, Allow once covers matching reads for up to
five minutes. Deny blocks matching retries in that command for up to five
minutes. Neither limit slides. These decisions end at process exit and
do not authorize saves, deletions or sensitive AWS operations. SSH, GPG
and Git credential helpers have their own rules.

[Approval controls](../Integrations/verified-launchers.md#approval-windows)
