# Separate service execution from package ownership

Support user services only, running as the invoking user. Reserve the `irnbru` identity for package management so a service does not inherit permission to rewrite installed packages; writable service data lives outside immutable package contents.

The earlier decision to manage boot-time machine services is superseded: users must configure system services themselves if they want them. `bru` refuses execution as root, including through `sudo`, and has no privileged runtime helper; privileged installation setup remains separate.
