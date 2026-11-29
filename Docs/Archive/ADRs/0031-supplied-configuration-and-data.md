# Supplied configuration and data stay in our prefix

Superseded by [ADR 0034](../../adr/0034-keg-local-supplied-examples.md): defaults now live
in keg-local `etc.example` and `var.example`, without prefix links.

Install bottle `etc` and `var` payloads as protected package contents. Preserve
them in `/opt/bru/pkg/<package>/<generation>/etc` and `var`, and expose their
files through the same conflict-checked public links used for other resources:
`/opt/bru/etc/...` and `/opt/bru/var/...`. Empty directories remain in the package
generation. `/opt/bru/opt/<package>` also provides access to the complete tree.

These are supplied defaults and seed data, not writable runtime directories.
They retain manifest verification, protected ownership/modes, bounded extraction,
and generation-local symlink validation. Approval covers these contents and
public links. Differing files from two packages cannot silently overwrite each
other. No new privileged destination or filesystem operation is introduced.

Users may copy the files into `/etc` or `/var` themselves when needed. Package
installation never creates, merges, updates or changes ownership of those system
configuration/data paths. IrnBru's existing private job/state directory under
`/var/lib/irnbru` is unaffected. Hooks remain disabled.

Keep the existing relocation of embedded runtime paths to `/etc` and `/var`.
Do not redirect runtime writes into immutable generations. Tools requiring setup
may need a manual copy or directory creation before use. Runtime-derived paths
remain exceptions handled through user reports and targeted mitigation; we do
not claim universal compatibility or add writable compatibility links.

This supersedes the planned automatic system config/data publication in ADR 0028
and the blanket rejection of etc/var payloads in ADR 0030. Such publication is
outside the current plan, rather than a prerequisite for general installation.

Validation: a publication fixture includes both configuration and seed data,
checks their review destinations, reads the installed public paths, and verifies
they resolve to read-only files in the protected generation. Existing conflict,
source-path, symlink and approval tests continue to apply.
