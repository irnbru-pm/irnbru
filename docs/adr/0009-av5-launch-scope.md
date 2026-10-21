# Focus av5 on a lean core and tool-centric experience

av5 is primarily for Max's own workflow. Its launch focuses on a fast, lean,
well-written core, useful approval windows, a tool-centric UI, and a very limited
catalog of signed tools. This supersedes the Node/npm-first launch plan and the
broader ecosystem package-manager brief. npm installation protections move to
v6; the earlier designs are retained as deferred proposals, not launch criteria.

Prune Varlock integration, Secret Proxies, and Homebrew hardening from av5.
Varlock support belongs on Varlock's side. Recognizing an executable installed
through Homebrew is distinct from hardening Homebrew or controlling its installs.

Rewrite the core engine with explicit security boundaries and focused validation.
Make tools the organizing unit of the UI. Improve approval windows with more
useful information and recognizable logos for major vendors. Logos are visual
identification aids, not evidence of software identity or authority.

The limited package manager supplies vendor-code-signed binaries where suitable,
preserving their signatures, and Automic Vault-signed Isotopes for tools without
suitable vendor-signed distributions. Keep patches minimal under ADR 0005.
This scope does not require npm install gates, a protected npm/npx cache, or
installation-script sandboxing for arbitrary registry packages. Existing decisions
about protecting av5-owned installations remain relevant to its small catalog;
they do not expand that catalog into a general ecosystem package manager.

Support explicit user enrollment of an exact SHA-256 as identifying an unsigned
tool going forwards, including tools such as herdr, and deprecate Launcher Bundles.
Hash matching establishes the enrolled file contents, not publisher identity or
runtime hardening. Warn clearly that code able to inspect or modify an unhardened
process may access secrets it receives or exercise its granted authority. Do not
claim that a hash match provides the same protections as Hardened Runtime, or
that every process can necessarily read every secret. Direct secret injection is
less central to the product; its removal has not been decided.

Limit SHA-based enrollment to single-binary products whose executable payload is
contained in that file. Multi-file products such as AWS CLI are ineligible: hashing
their entry point cannot identify the rest of the product. Do not expand this
mechanism into directory hashing or bundle generation for av5. This restriction
does not imply that a single binary cannot load other code or that its runtime
is hardened. How eligibility is established remains to be designed.

This changes the eligibility model currently defined for Verified Launchers in
the shared domain language. Before implementation, revise that canonical model
and the corresponding architecture to distinguish hash evidence from signed,
runtime-hardened identity. This ADR records the av5 direction, not a silent change
to the shipped product's eligibility rules. Binding file evidence to the live
execution and the authority granted by enrollment still
need design and validation.

When an unsigned tool updates and its SHA-256 changes, enrolling the new hash
requires explicit user Approval. A new hash cannot inherit the old enrollment
merely through a matching tool name, path, or discovered release. Automation may
discover candidate hashes but must not silently extend trust.

Record the installation filepath alongside its approved SHA-256. Approving a
replacement hash updates that installation's enrollment, preserving separately
enrolled versions at other paths. The path scopes enrollment; it does not replace
content verification. Path resolution, including symlinks and versioned package
manager paths, and the enrollment UI remain to be designed.

Provide reviewed defaults for common tools. Detached-process access becomes a
per-Launcher setting, with it enabled by default for herdr. This preference does
not itself establish identity, grant credentials, or justify accepting arbitrary
detached descendants. How retained provenance works with hash-enrolled unsigned
tools remains an implementation prerequisite.

Automatic discovery of relevant release hashes, potentially through existing
maintenance automations for Homebrew-installed tools such as herdr, is exploratory.
No automation change is decided here. Source verification and exact artifact
matching remain open; new-hash enrollment requires Approval as specified above.

Removing History is also exploratory. The current architecture requires a
persisted, verified Authorization Record before Secret release. Removing a UI
surface and removing that enforcement invariant are different decisions; neither
is implemented by this scope change. Resolve this explicitly before rewriting
that boundary.

The shared domain language, architecture, and positioning remain authoritative
for existing concepts. Record and reconcile deliberate av5 departures before
implementing them. A smaller product is not permission to omit verification,
request binding, or safe failure behavior.
