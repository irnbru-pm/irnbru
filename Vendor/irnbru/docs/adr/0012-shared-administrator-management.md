# Share package management among macOS administrators

All macOS administrators may manage the shared installation, rather than reserving control for the original installer, matching the intended UNIX administrative model. Apply one installation-wide AV policy; each user manages only their own user services.

Refuse package removal while a managed service requires it. Cross-user service tracking must support this rule without granting administrators service-control operations over other users through `bru`.
