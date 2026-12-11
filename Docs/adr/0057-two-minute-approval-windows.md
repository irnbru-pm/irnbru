# 0057. Remember matching approvals for two minutes

Several commands in one task may need the same credential. A human can
authorize reuse for matching requests from the same live launcher. The
authenticated helper stores this default-on preference locally.

Only a human approval followed by successful fulfillment opens a window.
Each successful use of the window resets its idle timeout to 120 seconds on a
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

For credential requests across an unendorsed intermediary, the window requires
an explicit choice and binds the outermost verified parent application and the
chain of executable paths. Matching can survive replacement of an intermediary
process if the application stays live and the path chain matches. Standing
launcher permissions still require intermediary endorsement.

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
- Credential use, save and delete have distinct windows. Approvals for unknown classifications apply to one request only.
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

[Approval controls](../Integrations/verified-launchers.md#approval-windows)
