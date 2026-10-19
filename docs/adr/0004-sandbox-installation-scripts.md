# Sandbox package installation scripts

Run package installation scripts under a macOS system sandbox profile, allowing
them to prepare the approved installation without acquiring authority to change
other protected installations. This adds an installation-time boundary while
preserving the separate, narrowly privileged publication step. It does not
introduce general-purpose sandboxing of installed tools during ordinary use.

Permit broad filesystem reads, subject to existing OS permissions, for build
compatibility. Deny filesystem writes outside the approved installation paths;
this does not grant write access to other installations sharing a parent prefix.
Temporary files and caches must fit within the allowed installation workspace
rather than introduce unrestricted writes elsewhere.

Read exclusions for known sensitive files are under consideration, not yet an
agreed policy. A list of known paths cannot establish that arbitrary readable
files contain no Secrets; broad read access is not a confidentiality guarantee.

The concrete profile, execution account, sensitive-file read exclusions, network
permissions, and supported macOS versions remain to be designed and validated. Scripts and
their descendants must not be able to bypass the profile or borrow publication
authority. Failure to establish the required sandbox must not silently fall back
to unsandboxed execution.

The profile-based `sandbox-exec` mechanism is marked deprecated in the macOS
manual. Record this as a platform dependency to validate, not an implemented
security guarantee. Account ownership alone is not evidence that the sandbox
enforces the intended boundary.
