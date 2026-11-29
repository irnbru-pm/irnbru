# Focus av5 on a lean core and tool-centric experience

Update November 10, 2026: [ADR 0022](0022-irnbru-package-manager.md) supersedes
the limited-catalog product boundary and establishes irnbru integration, starting
with `jq` and `gh`. Other security invariants remain; remote approvals are deferred
while the single-Mac product is completed.

av5 is primarily for Max's own workflow. Its launch focuses on a fast, lean,
well-written core, useful approval windows, a tool-centric UI, and a very limited
catalog of signed tools. This supersedes the Node/npm-first launch plan and the
broader ecosystem package-manager brief. npm installation protections move to
v6; the earlier designs are retained as deferred proposals, not launch criteria.

Set av5's minimum deployment target to macOS 27. Continue supporting Automic
Vault 4.x for users on earlier macOS versions. av5 does not need compatibility
paths for pre-27 systems; APIs introduced after macOS 27 still require appropriate
availability handling. This decision does not set an end date for 4.x support.

Require Apple Silicon for av5. Ship the app and helper for arm64; Intel builds
are outside the av5 support scope.

The MVP catalog consists of GitHub CLI (`gh`) and AWS CLI (`aws`). Herdr and pi
are deferred beyond the MVP, superseding herdr as the first complete implementation
slice. GitHub CLI is now the first complete implementation slice. Expand the catalog only
when a concrete need warrants it.

The initial implementation also includes the SSH Agent Gate and GPG Signing
Gate. Preserve their existing credential handling, signing behavior, and
authorization semantics while adapting them to the helper-owned engine and new
approval UI. These built-in integrations do not imply adding general SSH or GPG
package management to the catalog. Cross-product scope changes still apply.

Managed catalog installations use root-owned, versioned prefixes under `/opt/av`
and a narrowly scoped privileged installer, as specified in ADR 0012.

Preserve the current Automic Vault credential handling and authorization behavior
of `gh` and `aws` for launch. Adapt those integrations to av5-managed installation
and the rewritten engine without simultaneously redesigning their policies or
command behavior. Validate behavioral parity against the existing integrations.
Explicit cross-product decisions, including removal of persistent History and the
new approval surfaces, still apply; parity does not restore removed features.

Prune Varlock integration, Secret Proxies, and Homebrew hardening from av5.
Varlock support belongs on Varlock's side. Recognizing an executable installed
through Homebrew is distinct from hardening Homebrew or controlling its installs.

Rewrite the core engine with explicit security boundaries and focused validation.
Make tools the organizing unit of the UI. Use one Tools view containing installed
tools first and available catalog tools alongside them, rather than a separate
catalog view for installation. Selecting a tool opens one detail page bringing
together its installation status, credentials, and permissions. Show only the
sections relevant to that tool; grouping controls does not merge their authority
boundaries or disclose Secret values merely by opening the page.

Uninstalling a managed tool preserves its stored credentials and permission
settings for reinstallation. Deleting those is a separate explicit action.
Retaining settings does not bypass live identity verification: a reinstalled
tool must still meet the existing identity and policy requirements.
Refuse to uninstall while the tool is running; do not terminate it to uninstall.

A harness detail page shows its permissions across supported tools, such as
a Verified Launcher's GitHub and AWS access. Edits from a harness page and the corresponding
tool page update the same underlying gate policy for that Verified Launcher.
These are two views of one policy, not separate permissions or copies of rules.

Adding a Verified Launcher to a tool copies that gate’s current automatic-access
and denial boundaries. Future default edits apply to requests without a matching
row. For the nearest verified launcher, an explicit helper row takes precedence
over its verified endorsement by a parent. An unendorsed helper uses its own row
or the tool default. Observing a process creates no policy row.

Ship separate main-app and menu-bar-helper processes, with the helper
owning most machinery, and support Mac-to-Mac approvals through the relay under
[ADR 0010](../../adr/0010-helper-owned-engine-and-mac-approvals.md). Improve approval windows with more
useful information and recognizable logos for major vendors. Logos are visual
identification aids, not evidence of software identity or authority.

The limited package manager supplies vendor-code-signed binaries where suitable,
preserving their signatures, and Automic Vault-signed Isotopes for tools without
suitable vendor-signed distributions. Keep patches minimal under ADR 0005.
This scope does not require npm install gates, a protected npm/npx cache, or
installation-script sandboxing for arbitrary registry packages. Existing decisions
about protecting av5-owned installations remain relevant to its small catalog;
they do not expand that catalog into a general ecosystem package manager.

Package supported harnesses rather than enrolling unsigned executables by SHA.
Prefer an existing suitably packaged, signed distribution; where none exists,
maintain an Automic Vault package. This packaging work is deferred beyond the
MVP for herdr and pi. The earlier proposal to package herdr as an app and verify
an existing pi bundle remains future work, not a launch requirement.
Keep normal command-line invocation usable as part of each package's integration.

This replaces the previous SHA-enrollment proposal entirely, including per-path
hash enrollment, changed-hash approvals, and automated discovery for enrollment.
It does not prohibit integrity hashes used internally in packaging or verification.
The generic user-facing Launcher Bundle enrollment feature remains deprecated;
maintained app packages in the catalog replace that workflow. Existing packaging
code may be reused where it meets the catalog's requirements.

An app bundle alone does not establish eligibility. Each supported harness must
meet the canonical live identity, code-signing, and runtime-protection requirements
for a Verified Launcher. Verify the actual packaged execution path, including its
CLI entry point and detached operation, before claiming those protections.
Packaging does not itself grant credential authority or establish that all code
a harness can load is trusted. No hash-based exception to Launcher eligibility
is planned. Direct secret injection is less central to the product; its removal
has not been decided.

Provide reviewed defaults for common tools. Detached-process access becomes a
per-Launcher setting. The proposed herdr default is deferred with its packaging.
This preference does
not itself establish identity, grant credentials, or justify accepting arbitrary
detached descendants. Validate retained provenance for each supported packaged
harness; the setting must not bypass live identity checks.

Remove persistent Authorization History and the record-before-release requirement
from av5 under [ADR 0011](0011-remove-persistent-authorization-history.md).
Retain the policy and live operational state needed for enforcement, including
Blessing contents required for reblessing diffs. This is an intentional change
to the old recording invariant, not removal of authorization checks.

The shared domain language, architecture, and positioning remain authoritative
for existing concepts. Record and reconcile deliberate av5 departures before
implementing them. A smaller product is not permission to omit verification,
request binding, or safe failure behavior.
