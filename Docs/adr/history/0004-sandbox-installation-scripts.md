# Sandbox package installation scripts

Status: deferred v6 proposal under ADR 0009. Not an av5 launch requirement.
See [the current launch scope](0009-av5-launch-scope.md).

Run package installation scripts under a macOS system sandbox profile, allowing
them to prepare the approved installation without acquiring authority to change
other protected installations. Preserving those installations protects the tools
that participate in credential use. This adds an installation-time boundary while
preserving the separate, narrowly privileged publication step. It does not
introduce general-purpose sandboxing of installed tools during ordinary use.

Permit broad filesystem reads, subject to existing OS permissions, for build
compatibility. For global installs, deny filesystem writes outside the approved
package workspace; this does not grant write access to other installations
sharing a parent prefix. For project-local installs, permit writes throughout
the approved project directory, including outside `node_modules`, so scripts can
generate project files. Deny writes outside that directory. The writable scope
is part of the approved operation.
Temporary files and caches must fit within the applicable writable workspace
rather than introduce unrestricted writes elsewhere.

The profile's scope is filesystem write confinement. Do not add sensitive-file
read exclusions or network restrictions in this increment. Existing OS access
controls still apply; the profile makes no Secret-confidentiality guarantee.

The concrete profile, execution account, and supported macOS versions remain
to be designed and validated. Scripts and
their descendants must not be able to bypass the profile or borrow publication
authority. Failure to establish the required sandbox must not silently fall back
to unsandboxed execution.

The profile-based `sandbox-exec` mechanism is marked deprecated in the macOS
manual. Record this as a platform dependency to validate, not an implemented
security guarantee. Account ownership alone is not evidence that the sandbox
enforces the intended boundary.
