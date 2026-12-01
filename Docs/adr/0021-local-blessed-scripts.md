# 0021. Bind script permissions to reviewed bytes and a live execution

Signing an interpreter identifies the program reading a script. Its signature says nothing about who changed the script or which credentials its author needs. A Blessing records the reviewed script snapshot and its declared gate permissions. Reblessing shows the diff, complete script and endorsements that will carry forward.

`bru run` uses the Swift snapshot runner linked into the Rust CLI. The helper authenticates the runner, binds the child execution to the reviewed snapshot and checks ancestry and revocation on subsequent requests. The environment marker used for shell re-execution is a convenience. Only the helper’s live execution record carries authority. Endorsing a Verified Launcher can authorize a run from that launcher. Starting an authority-bearing run from another launcher requires review under the applicable approval rules.

Permissions describe the operation. A verified Git-over-SSH grant can authorize the selected SSH key for that Git operation. A general SSH grant can cover one enrolled key or any enrolled key across destinations. GPG signing can use the selected key. Explicit denials still apply. These distinctions matter when reviewing a release script that can fetch, push or sign.

Review also identifies the interpreter. Other supported absolute interpreter paths receive a prominent warning because their startup behavior can affect what runs. A Blessing covers IrnBru-mediated operations. The script still runs with its ordinary user privileges.

[Runner](../../Sources/IrnBruScriptRunner) · [Blessing service](../../Sources/IrnBruHelper/BlessingService.swift) · [Manifest syntax and permission scopes](../Integrations/blessed-scripts.md)
