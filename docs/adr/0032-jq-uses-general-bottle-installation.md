# jq uses the general bottle installer

`jq` is an ordinary Homebrew core package. Both `bru install jq` and the jq
sidebar action prepare a fresh dependency closure in the isolated worker,
review the exact plan in the helper, and publish under `pkg/<name>/<generation>`.
The sidebar reads general bottle inventory. There is no pinned jq candidate,
bundled jq artifact, dedicated publisher, or `bottles/` write path.

The signed app may request the helper's existing bottle operation for jq; the
package CLI retains general formula access. Both use the same concrete review,
per-Mac authentication, connection/revision checks and one-use root approval.
Neither accepts caller-provided manifests or publication paths. The old fixed
jq RPCs reject requests so older clients cannot recreate the old layout.

An existing legacy `/opt/bru/bin/jq` remains a conflict. Normal installation
does not overwrite it or delete its generation. During development, stop the
installer and move that exact legacy command link into a root-owned backup before
reinstalling; retain the old generation so existing processes keep their files.
This is operator maintenance, not automatic migration or general removal.

Remaining package-specific publishers are gh (credential-aware Isotope) and AWS
CLI (vendor distribution plus our credential launcher). Their source differences
are intentional; their separate `gh/`, `aws/` and `aws-launchers/` layouts remain
transitional. `cli/<digest>/bru` is the package manager's own bootstrap installation.
SSH-agent and GPG helpers are app-bundled components, not additional bottle
publishers. No generation naming change is included here.

The live jq bottle contains an embedded configure diagnostic with historical
prefix/libdir arguments, observable through `jq --build-configuration`. The
unpinned-path scan recognizes only that exact NUL-terminated diagnostic form in
an arm64 Mach-O file; it is not a runtime search path. Other strings, load paths,
text files and symlink targets still undergo the full rejection check. This is
a narrow metadata compatibility rule, not a separate jq publisher or a blanket
exception for paths anywhere in its executable.

Live verification on 2026-11-10: the app installed jq 1.8.2 and oniguruma 6.9.10
through the general review. `bru install jq` then reused the same generations.
The sidebar reports Installed, inventory lists jq once, and the command points
into `pkg/jq/<generation>/bin/jq`. Arithmetic and regex checks passed; `otool`
confirmed exact jq/oniguruma generation paths. Write-open probes against the
command, dependency and manual page were denied. Package IPC rejection checks
also passed. The legacy link was backed up and its old files were retained.
