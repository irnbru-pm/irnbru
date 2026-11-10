# Trust official Homebrew core hooks to edit shared etc

Official Homebrew core formulae are trusted code. Allow their hooks to edit
`/opt/bru/etc` as well as their own keg and private temporary directory. The
remaining prefix restrictions protect against mistakes, not a presumption that
core formulae are malicious. Network and mode-changing restrictions remain.

The parent resolves packages exclusively through the fixed official core API
and verifies official bottle locations. It explicitly grants the worker the
core exception; the default worker profile has no shared write access. A missing
trust designation stays confined. Third-party formulae are untrusted and remain
unsupported. A future third-party loader must not infer trust from a formula's
self-declared name or tap field.

The `etc` root must be a real directory inside the protected prefix. The
exception must not authorize writes through symlinks into other kegs, manager
state, or outside the prefix. Package activation still waits for hook success,
but a failed hook can leave shared `etc` edits behind; those writes are not part
of the activation rollback.

Keep the existing certificate and Node adaptations. They provide stable public
links to keg-local generated assets and do not need a compatibility migration.
This decision amends the shared-write restriction in ADR 0010.
