# Isolate the av5 process scaffold from av4

Stage 1 uses `com.automicvault.av5` for the main app,
`com.automicvault.av5.helper` for the nested menu helper, and
`com.automicvault.av5.engine` for the management Mach service and LaunchAgent.
Both binaries use Hardened Runtime and Developer ID signing. Each XPC connection
requires the peer's exact role identifier and AV Team ID under an Apple trust
anchor, rejecting a `get-task-allow` entitlement. The helper also requires the
same effective user. A matching path or advertised name is not authentication.

Use a user LaunchAgent with RunAtLoad and no KeepAlive, matching the existing
launchctl lifecycle approach. The main app bootstraps it when necessary and offers
explicit kickstart recovery. The helper writes/removes only its own login plist
for the startup preference. Disabling login startup leaves the live job running;
manual app launch can still bootstrap the service. Main-app exit leaves the
helper running. The helper's Quit action notifies authenticated UI connections
before exiting. A wedged client cannot indefinitely prevent helper exit.

The engine actor owns the snapshot and startup state. XPC exposes two typed,
versioned operations: read snapshot and change login startup. The snapshot is
bounded and version-checked at the UI. There is no arbitrary selector dispatch,
filesystem path parameter, Secret operation, or approval operation. Unsupported
protocol versions cannot mutate state. Persistence failure cannot report a
successful model change. Connection failure disables the UI controls and reports
unavailability rather than implying protection is active.

All runtime configuration uses av5-specific names. Stage 1 reads no av4 Keychain
items, policies, sockets, registrations, or credentials. Its clone of the AV gh
fork uses a separately reserved `.av5.approval` endpoint for later integration;
that endpoint is not the management service and is not implemented yet.

This scaffold does not establish the future credential gate's Launcher identity
or authorization implementation. Those checks remain required in later stages.
Canonical shared definitions are reconciled in av's ADR 0081 without changing
av4 implementation or protections.
