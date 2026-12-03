# Rustup integration plan

Make `rustup toolchain install stable` work like `npm install -g typescript`.
Bru prepares the download in isolation, shows exactly which toolchain would
become available, and publishes it machine-wide after approval. Choosing which
installed toolchain to use is a per-user or per-project decision.

## First release

1. **Install the manager.** Have `bru i rustup` publish Bru-managed launchers
   for rustup and the supported tool proxies, including cargo and rustc. Use
   Bru’s package upgrade flow for rustup itself. Check for command conflicts
   with an existing Bru Rust installation before publication.
2. **Capture the request.** Route explicit toolchain installs, updates and
   removals through the same CLI-to-helper path as global npm changes. Start
   with official stable, beta, nightly, pinned versions and dated nightlies for
   the native macOS host. Parse requests into a toolchain, host and profile.
   Reject unsupported options, custom toolchains and distribution mirrors
   before preparation. [Rustup toolchain names](https://rust-lang.github.io/rustup/concepts/toolchains.html)
3. **Prepare a complete toolchain.** Give the existing isolated worker a
   rustup-specific request and permission to execute the exact Bru-owned
   rustup binary. Clear inherited configuration, set HOME, RUSTUP_HOME and
   CARGO_HOME inside the job, disable self-update and use the official Rust
   distribution service. Verify the resolved distribution manifest and its
   component checksums. Record the manifest digest, release date, exact
   version, host, profile, components and targets alongside the prepared tree
   digest. Keep downloads, rustup settings and caches outside the tree offered
   for publication. [Rustup installation directories](https://rust-lang.github.io/rustup/installation/index.html)
4. **Review and publish.** Extend the helper’s prepared-generation validation
   with a Rust toolchain layout and an allowlist of proxy names. Validate paths,
   links and file digests, then show the resolved release, components, targets
   and any change to the current channel. On approval, publish that exact tree
   to the root-owned store and atomically switch the channel reference. If a
   concurrent operation moved the reference since review, require fresh review.
   Cancellation or failed verification leaves the previous toolchain usable.
5. **Select and run.** Prototype proxy dispatch against a read-only published
   sysroot before committing to its layout. Check that cargo invokes rustc and
   rustdoc from the same generation and that Cargo’s normal user cache works.
   Honor installed-toolchain selection through `+toolchain`, environment,
   directory overrides, project files and the user default in upstream order.
   If a project requests a missing toolchain or component, print the explicit
   install command. Opening a checkout must never silently publish software.
   [Rustup override precedence](https://rust-lang.github.io/rustup/overrides.html)

## Components, targets and removal

Follow the basic install with `rustup component add` and `rustup target add`.
Prepare a replacement generation from the selected release and desired set,
show the delta, then switch on approval. Preserve installed components and
targets on channel updates, failing visibly if the new release lacks one.
Apply the same review to removals. A toolchain uninstall should identify the
machine-wide reference being removed and leave other installed releases usable.
Keep `cargo install` and Cargo build scripts outside the toolchain install flow.

## Acceptance checks

- Install a pinned release and a floating stable channel. Repeat an identical
  request and confirm it needs no new approval. Advance stable between review
  and approval and confirm the helper publishes the reviewed bytes.
- Exercise wrong checksums, escaping links, conflicting command names, a
  cancelled update and simultaneous updates. Each must preserve the active
  release or publish exactly one approved replacement.
- From two user accounts, select different installed releases and build a
  small crate offline. Verify the compiler sysroot, project override
  precedence, and behavior when a checkout requests a missing nightly.
- Add a cross-compilation target, update the channel, and remove the target.
  Verify that review lists the changes and that an interrupted operation
  leaves a complete toolchain available.

## Feasibility results, 2026-12-03

Tested rustup 1.29.3 on Apple silicon with temporary homes and the official
Rust 1.100.1 minimal profile.

- **Preparation.** A copy of Bru’s sandbox profile with execution permission
  for rustup installed cargo, rustc and the native standard library. Rustup
  exited successfully and reported “error reading rustc version” when the
  sandbox blocked its final compiler probe. Keep execution of staged programs
  disabled and obtain the review version from verified distribution metadata.
- **Relocation.** Moved the sysroot into a generation directory and linked its
  canonical toolchain name from a fresh rustup home. With network access and
  writes to the generation denied, Cargo built a dependency-free crate,
  passed its doctest and generated its documentation. The verbose log showed
  both rustc and rustdoc from that generation.
- **Selection.** A project pin selected 1.100.1 over the 1.92.0 user default.
  The environment overrode the project, and an explicit +1.100.1 overrode the
  environment. With RUSTUP_AUTO_INSTALL=0, a missing dated nightly produced an
  install hint and left the installed toolchain list unchanged.
- **Missing components.** With auto-install disabled, rustc succeeded even
  though rust-toolchain.toml requested Clippy and the minimal toolchain lacked
  it. Compare requested components and targets with the approved generation
  receipt before dispatch to provide the diagnostic in step 5.

These probes used one normal user account and temporary toolchain links.
The signed worker identity, helper-owned links, approval transaction,
concurrent updates and access from a second account still need integration tests.

## Live install verification, 2026-12-03

On Apple silicon, the signed CLI opened separate IrnBru reviews for rustup
1.29.3 and Rust 1.100.1. The toolchain download ran as `_irnbru_prepare`.
After approval, the installer published the minimal profile under
`/opt/bru/pkg/rustup.1.100.1`. The compiler and Cargo were root-owned with mode
0555, and the receipt was root-owned with mode 0444.

A second install kept the same generation without prompting. A project pin
selected it for an offline Cargo build and passing rustdoc test. A separate
project requesting Clippy received the explicit component install command.
The live run used one macOS login. [Repeat the signed install test](../../Tests/Integration/test-rustup-install.sh)
