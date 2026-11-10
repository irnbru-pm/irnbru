# Start with strict post-install sandboxing

Amended by [0016](0016-core-etc-trust.md): official-core hooks may edit shared `etc`.

Keep the existing package layout rather than introducing separate prefixes for packages with hooks. Run post-install hooks as `irnbru` under a mandatory macOS sandbox, initially permitting writes only to the current package's versioned directory and private temporary storage, with networking disabled. Place hook HOME and cache locations in private working storage; other packages, shared destinations, the executable, AV policy, locks, and package-manager metadata remain protected.

Apply restrictions to hook subprocesses as well, and fail closed if confinement cannot be established. Treat compatibility failures as evidence for reviewing narrowly scoped exceptions, not as permission to disable sandboxing or allow the entire prefix. No shared-write exceptions are approved yet; sandbox behavior under the selected identity mechanism requires implementation-time validation.
