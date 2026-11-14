# 0044: Remove the standalone bru implementation

Status: Accepted

The vendored standalone CLI still advertised execution environments and service
management, and carried a separate mutation path that IrnBru does not use. Its
parser and tests made unsupported commands appear supported.

Keep one executable entry point: the integrated XPC client. Remove the unused
standalone manager, worker, installation script, service/execution modules, and
their tests and documentation. Default builds select the integrated feature;
building without it cannot produce a bru executable. Retain the resolver,
checksummed preparation, confinement, and Swift publication/approval boundary.

The supported commands are plan, install, upgrade, uninstall and list. Reject
obsolete command names and execution aliases before dispatch. Internal app
update discovery remains read-only. No new publication or credential authority
is introduced, and existing installed package files are not changed by this
source cleanup. Vendored upstream provenance/license documents remain clearly
identified as historical.
