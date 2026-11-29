# Start with ordinary Mac approval windows

Status: the authentication choice below is revised by
[ADR 0010](../../adr/0010-helper-owned-engine-and-mac-approvals.md): preserve configurable
Touch ID per Mac for all approval windows, including requests from other Macs.
ADR 0009 adds richer request information and major-vendor logos. The npm
installation-prompt policy below is deferred with npm protections to v6; it is
not an av5 launch requirement.

Approval windows present requests for supported gated operations; they are not
general package execution prompts. Each Authorization Decision applies only to
the complete request presented. Persistent permission changes policy for future
decisions, not the write authority of the current operation.

Installation prompts lead with a concise summary of what will change, with the
resolved package details available to expand. Making installation visible and
deliberate is part of the product experience, not an additional security claim.
The summary and expanded details describe the same resolved installation plan;
collapsing details does not change the scope of the Authorization Decision.

Installation prompts offer “Allow once” and “Always allow this Verified
Launcher.” Allow once authorizes only the presented operation. The persistent
choice also establishes the launcher's installation policy under
[ADR 0007](0007-separate-installation-and-execution-policies.md). Explain that it
covers future installation changes, including upgrades and removals, across
local, global, and managed cache installations; it is not limited to the displayed
package. It grants no credential authority. Future requests still require live
Launcher verification and their own bounded Authorization Decisions.

Without required Touch ID, a button-based approval action does not establish
physical human presence against software able to operate the UI. Do not present
that interaction as biometric authentication.
This decision applies to the separate av5 experiment and does not change existing
Automic Vault protections.
