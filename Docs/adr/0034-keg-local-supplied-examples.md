# Keg-local supplied examples

> Superseded for configuration by shared live `/opt/bru/etc` publication. The variable-data decision still applies.

Normalize Homebrew's
`.bottle/etc` and `.bottle/var` (or top-level `etc` and `var`) into `etc.example`
and `var.example` inside the protected package generation. Preserve empty
directories. Reject redirected source directories and conflicting destinations;
never merge or overwrite ambiguous defaults. Subsequent manifest validation still
rejects escaping or broken links.

No configuration/data links are published at the prefix root. Different packages
can carry the same example filenames independently. Users can inspect and copy
examples through `/opt/bru/opt/<package>/etc.example` and `var.example`.

Keep embedded runtime paths relocated to system `/etc` and `/var`. No system
writes, setup hooks, permission relaxation or writable installation trees are
introduced. Copying configuration and creating runtime directories remain manual.

The current installer records the examples in the sealed keg manifest. [Versioned keg publication](0055-versioned-homebrew-kegs.md)
