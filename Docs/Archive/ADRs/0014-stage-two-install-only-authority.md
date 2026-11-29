# Stage two installs gh; removal waits for stronger enforcement

Update: [ADR 0016](0016-immutable-generation-updates.md) supersedes the launch-exclusion requirement for updates. Published generations are retained; removal and cleanup remain disabled.

Stage two implements initial installation of the pinned gh Isotope. Updates and
removal remain unavailable until we can enforce the running-tool invariant in
ADR 0012. A process scan cannot exclude a launch already entering exec; changing
file permissions does not close that race. The user explicitly chose to leave
removal disabled rather than introduce a cooperative command launcher.

The unprivileged helper validates the shipped artifact against a compiled catalog.
A separate root LaunchDaemon, registered through SMAppService with macOS
administrator approval, independently validates the exact bytes, expected signing
identity, hardened runtime, and absence of entitlements. It accepts requests only
from the signed AV5 helper. Its interface accepts no caller-selected path,
command, archive, or script. Installation authority conveys no Secret access.

Stage two ships one locally built and signed artifact in the app's sealed
resources. It has no runtime download or archive extraction path. The catalog
hash identifies this exact artifact; it is not SHA-based Launcher enrollment.

Published files live under `/opt/av/av5/gh/<digest>` with a command link at
`/opt/av/av5/bin/gh`. Root ownership, restricted modes, and rejection of extended
ACLs prevent ordinary-user writes. Directory descriptors and no-follow opens
reject redirected paths. A lock excludes concurrent installer mutations.
Existing commands are never replaced. A private staging directory is published
before its command link; interruption may leave a verified generation that a
retry can publish without replacing its executable. Published executables are
never removed on rollback, because direct execution may already have started.

Removal is rejected by the privileged service before filesystem initialization,
as well as being absent from the UI. No update operation is exposed. These
restrictions remain even when a process scan reports no running tools. The
installation does not alter PATH, adopt existing packages, or touch av4's files.
Credentials and approval gates remain unavailable until later stages.

The boundary protects against ordinary-user modification, not an administrator
or kernel compromise. Root installation, service registration, and authenticated
live daemon IPC require validation after the administrator enables the service;
unprivileged fixture tests do not establish those properties on their own.
