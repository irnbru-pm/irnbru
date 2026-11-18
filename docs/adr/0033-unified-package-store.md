# One package payload store

Homebrew layout and runtime-pinning requirements are superseded by
[ADR 0055](0055-versioned-homebrew-kegs.md). Credential-integrated distributions
retain their existing generation rules.


Update: CLI setup now symlinks `/opt/bru/bin/bru` directly to
`/Applications/IrnBru.app/Contents/MacOS/bru`. The bundled signature is checked
during setup; no new CLI generations are copied. Existing generations remain
for running processes. Moving or deleting the app breaks the command link.


Accepted: all newly published package payloads live under
`/opt/bru/pkg/<name>/<generation>/`, including the gh Isotope, AWS CLI and
app-supplied bru client. Full generation hashes remain unchanged in meaning;
this decision does not introduce version-based paths or generation cleanup.

```
pkg/jq/<generation>/bin/jq
pkg/gh/<artifact-sha256>/gh
pkg/aws-cli/<combined-sha256>/bin/aws
pkg/aws-cli/<combined-sha256>/vendor/aws
pkg/aws-cli/<combined-sha256>/vendor/…
pkg/bru/<artifact-sha256>/bru
```

Public commands remain links in `/opt/bru/bin`. Homebrew packages retain their
`opt`, library, include, share and supplied etc/var links. App components remain
inside `/Applications/IrnBru.app`. Runtime state is not package payload.

Preparation and receipt formats remain source-specific: Homebrew provenance and
pinned dependencies, the compiled gh catalog, AWS vendor manifests and the signed
app's CLI bootstrap have different verification requirements. Sharing a store
must not erase those checks or make one source eligible for another's authority.
The common publication invariants are protected staging, validation before
activation, immutable generations, conflict checking and retained old files.
General bottle plans reserve `bru`, `gh`, `awscli` and `aws-cli`.

AWS now publishes vendor files and its credential launcher as one generation.
The generation identity binds the vendor manifest hash and launcher hash. A
protected receipt records both; validation checks every vendor file, the expected
vendor signer/runtime protections, and the launcher hash and expected IrnBru
signer/runtime protections. Only one command link changes on activation.
The launcher selects the vendor executable beside its own kernel-reported path,
not through a separately mutable `aws-vendor` link. The helper requires that
same-generation relationship before registering a credential-use request.

All package path components are opened separately with no-follow checks and
protected ownership/modes/ACLs. Old gh/AWS store paths are no longer credential
Targets. Installation approval still grants no Secret Use or arbitrary execution
authority. Running-tool deferral and retained-generation rules remain in force.

Existing development installations need explicit transition: retire the old
command links into a protected backup and reinstall through the current approved
publisher. Keep old payload directories intact; do not move or delete files that
could still be executing. CLI setup can replace its exact old bootstrap link,
after copying and verifying the signed client from the installed app anew.
