# bru name and cache layout

The command and Rust package are `bru`, installed under `/opt/bru`. Its worker is
`bru-worker`, its signing identifier is `dev.mxcl.bru`, and its AV request uses
`tool=bru` and `bru_protocol=1`. User-service labels and data paths use `bru` too.
The dedicated service account remains `irnbru:irnbru`.

Downloaded bottles live in `/opt/bru/var/cache/bru`, with `blobs` and `tmp`
subdirectories. Installation and cleanup use this same cache. The installer
creates the cache directories with package-account ownership; runtime identity
checks reject symlinks or directories writable by the invoking user. Transaction
and enforcement state remain in `/opt/bru/.state`.

This is a fresh prefix, with no compatibility command or automatic migration.
Packages must be reinstalled to relocate them correctly. Existing service data
requires deliberate migration. Both sides of the AV integration must be updated;
unrecognized clients and replies continue to fail closed.
