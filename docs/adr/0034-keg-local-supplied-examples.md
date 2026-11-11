# Keg-local supplied examples

Supersedes ADR 0031's payload naming and public links. Normalize Homebrew's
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

The preparation recipe is `full-bottle-v2`, giving corrected packages new
identities. Existing v1 receipts remain readable; new publication plans require
v2. Old generations and links are not silently migrated or removed.

## Validation

November 10, 2026: 46 integrated Rust tests and 50 installation tests passed.
Installed signed build `build/staged.mbp1Js/IrnBru.app` and reinstalled tinyproxy
1.11.3 through normal review. Its v2 generation has a protected
`etc.example/tinyproxy/tinyproxy.conf` and empty `var.example/log/tinyproxy` and
`var.example/run/tinyproxy` directories. Neither prefix-level etc/var paths nor
system configuration/runtime paths were created. A temporary configuration copy
passed a loopback-only HTTP proxy test; the test server was stopped afterward.
Existing v1 packages still appeared in inventory. The old tinyproxy generation
was retained, with its former public links backed up under
`/opt/.bru-tinyproxy-links.zu6aso34`.
