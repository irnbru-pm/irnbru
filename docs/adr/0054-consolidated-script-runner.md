# Consolidate script execution into bru

`bru` statically links the existing Swift snapshot runner instead of executing a
separate `IrnBruCLI` process. This preserves ADR 0021's reviewed-byte delivery,
suspended-child registration, environment filtering, ancestry, and revocation
checks without maintaining a second implementation in Rust. Cargo builds the
static Swift product; no extra executable or project dylib is distributed.

The script service accepts the `dev.mxcl.irnbru.bru` identity only at the helper's
own bundled client path or a protected, content-addressed installed bru generation.
Live signature, runtime, entitlement, user, and execution-identity checks remain.
bru is ancestry, never an endorsable Launcher. Retired `dev.mxcl.irnbru.cli`
processes remain detectable for approval-required fallback but cannot register
new executions. Existing `av` aliases point to bru. The app/helper and installed
CLI must be updated together; stored Blessings are unchanged.
