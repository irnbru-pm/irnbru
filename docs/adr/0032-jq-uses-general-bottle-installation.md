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
