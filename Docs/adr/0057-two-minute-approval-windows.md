# 0057. Remember matching approvals for two minutes

Several commands in one task may need the same credential. **Sustain approvals for a short window** lets the same launcher reuse an approval while the task is active. It defaults to enabled on this Mac. The helper authenticates changes made during onboarding or in General settings and stores the preference locally.

An eligible request from a signed, hardened Verified Launcher with library
validation enabled presents **Allow** and **Deny** by default. Choosing
**Allow** opens the window after successful fulfillment. The prompt explains
the two-minute duration. If library validation is disabled, the launcher is
verified by its protected installation path, the request passes through an
unendorsed intermediary, or the request is ordinary SSH authentication, the
prompt offers **Allow once** and **Allow for 2 minutes**. Both the helper card
and the tool page follow these rules. Turning remembered approvals off makes
approval one-time.

For credential prompts, IrnBru names the outermost verified parent application
above an unendorsed intermediary. **Allow for 2 minutes** covers the same live
application and the same chain of executable paths, even when those
intermediary processes are started afresh. Standing launcher permissions
still require intermediary endorsement.

Only a human approval opens a window. Each successful use of that window
resets its idle timeout to 120 seconds on a continuous clock that includes
sleep. Failed requests and approvals from standing policy do not renew it.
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
window even when its standing policy requires library validation. The prompt
names the launcher and explains that code loaded into its process could exercise
the approved credential access, including matching repeats during a timed window.
Both choices leave the standing launcher policy untouched. At expiry the helper
evaluates the next request under that policy again. Missing hardened runtime,
unsafe entitlements and failures to verify the launcher remain ineligible.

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

The menu bar counts open windows and lists their scope, time remaining and an
**End window** action. Turning off the setting closes all windows immediately.
Windows live in helper memory and expire on launcher exit or helper restart.
A timed denial expires two minutes after the user issues it, even if requests keep matching it.

**Flash the menu bar icon on auto-approval** is a separate default-on choice
in onboarding and General settings. Successful automatic approvals briefly dim
alternating halves of the icon for 0.4 seconds, including approvals from
standing policy and script rules. This follows Automic Vault's feedback pattern.
