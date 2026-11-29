# Isolated declarative installation steps

Extend ADR 0038's package-specific adaptations with reusable declarative file
preparation. The Rust worker remains unprivileged and sandboxed; the Swift helper
owns approval, and the privileged Swift installer alone publishes sealed files.
The installed CLI requests operations over authenticated XPC and never executes
installation hooks itself.

The integrated path reuses the existing post-install file operations through a
separate restrictive entry point. It preflights the complete recipe and accepts
mkdir, mkdir_p, touch, copy, move, move_children, remove, write, inreplace and warn,
with supported existence/platform guards. Paths must stay in the unpublished
formula keg. Recursive operands and path ancestors cannot traverse symlinks.
Guard results are cached across steps as in Homebrew. Unknown steps, execution,
sudo, glob operands, link operations, permissions commands, home/system paths,
and other-formula paths remain unsupported and fail before publication. Errors
identify the formula, step number and operation rather than rejecting a package
merely because it has hooks.

Preparation runs before relocation and sealing. Supplied etc/var files become
keg-local etc.example/var.example; embedded runtime paths retain the established
system /etc and /var convention. The worker never publishes live configuration.
No additional sandbox read, write or execution permission is introduced. Existing
reviewed Node, OpenSSL and CA adaptations remain because their runtime preparation
is not equivalent to Homebrew's shared mutable prefix operations.

## Host lifecycle actions

A hook that only manages existing host services is not a file preparation step.
It may be replaced with explicit manual instructions only after reviewing both
its exact declarative recipe and script bytes. Arbitrary run steps are never
silently skipped. The initial reviewed case is container's
ensure-container-stopped.sh -a (upstream 1.7.1; SHA-256
fc8c536390e0fc376b17aeb58b802cbcd7a7bbc91556748dc01566f36b4b6b89).
It shuts down com.apple.container launchd services and creates no package assets.
IrnBru does not execute it or terminate any containers. The installation review
instructs the user to stop existing services before proceeding and restart them
afterward; a fresh installation with no running service needs no shutdown.
This is an explicit user responsibility, not an OS-enforced service-idle claim.
Kernel installation and service startup remain separate user actions.

`full-bottle-v5` identifies generic file preparation and the reviewed lifecycle
adaptation. Bounded, printable preparation notices live in the generation
identity, are included in the approval digest through the manifest, and appear
in the installation review. Changed instructions therefore change identity and
require a new review. Older generations remain readable and retained.

## Validation

November 12, 2026: three focused confinement tests, 54 Rust integration-library
tests and 65 Swift installation tests passed. Tests cover unsupported recipes
before mutation, outside paths, recursive symlink operands, formula-independent
file operations, changed lifecycle scripts and notice/approval identity binding.
The real container 1.7.1_1 bottle prepared and sealed through Swift validation.

Installed container through the real isolated account, signed XPC services and
user-approved review. The public command reports version 1.7.1 and displays help;
the generation and executable are not user-writable. Its protected receipt
contains the reviewed lifecycle notice. No container service was started or
stopped and no kernel was downloaded. Plugin dispatch requests running system
services, so full container execution remains untested. No general
arbitrary-script executor or automatic service management is introduced.
