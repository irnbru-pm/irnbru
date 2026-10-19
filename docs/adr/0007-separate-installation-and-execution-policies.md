# Separate installation and execution policies

Status: partially superseded by [ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md).
The installation policy below remains current. The execution-policy design and
its first-increment requirements are historical and deferred, including package
rules, cache-hit authorization, and project-local execution prompts.

Installation authority and execution authority have separate Authorization Gates
and Authorization Policies, distinct gate identities and policy records, and
separate controls in the UI. Reuse the existing authorization machinery rather
than duplicate it. Both default to Approval Required and support policy rules
for Verified Launchers from the first increment.

Installation policy covers installing, upgrading, removing, and replacing
packages. Execution policy covers the requested command. Neither grants the
other authority. Policy evaluation binds the live Verified Launcher and complete
request; installation decisions additionally bind the resolved plan and package
inputs. Automatic permission never grants general filesystem or cache-write
authority, bypasses verification, or relaxes sandbox and publication boundaries.

A cache hit needs execution authorization. A cache miss needs installation and
execution authorization. One approval window may present both decisions while
preserving their separate scopes; both must allow the operation to proceed.
Installation authorization includes the approved installation scripts, not
permission to run the installed command afterward.

Installation policy uses a standard gate-wide permission, analogous to the
existing Homebrew gate, without named-package rules. For each Verified Launcher,
automatic installation permission is on or off; off means Approval Required,
not an unconditional denial. The gate has a configurable Default Policy that
starts at Approval Required. Users may explicitly enable automatic installation
in that default, but this broad delegation is discouraged and must be clear in
the UI. As in the existing model, a default allow applies only to eligible
Verified Launchers, never to unverified software.

Use one installation permission for local, global, and managed cache installs
in the first increment. Do not expose separate local/global switches or imply
that project-local package code is safer to execute. Installation destinations
still differ in persistence and replacement scope; each request retains its
exact destination, applicable sandbox write scope, and protected publication
requirements. A unified policy does not merge those enforcement boundaries.

Execution policy supports a Verified Launcher rule for a named package and an
explicit broader rule permitting any package through the execution gate. A
named-package rule expresses continuing trust in that package, including future
versions; an update does not itself require renewed execution permission.
Installing the update remains independently subject to installation policy.
These rules do not remove live Launcher verification, request validation, or
protected installation integrity checks. Package execution rules permit any
arguments in the first increment; arguments remain part of each complete
Authorization Request. Exact package identity matching remains to be designed.

When npm/npx resolves a project-local package instead of a protected cached
installation, execution requires an Approval prompt in the first increment.
A mutable local copy cannot inherit a protected package's execution permission
merely by presenting the same package name. Do not add project-specific controls
or prompt exemptions in this increment; experience the approval friction before
designing changes to it.

Ordinary project scripts invoked through `npm run`, `npm start`, or `npm test`
do not require execution Approval in the first increment. Do not extend the
execution gate to these commands now. This is distinct from project-local
package execution through npm/npx, which retains its Approval requirement.
Installation lifecycle scripts remain covered by installation authorization
and the installation-script sandbox. This limited execution gate does not
claim to mediate every way project code can run.

This revises the earlier fresh-human-Approval-only installation policy in
ADR 0001. Fresh Approval remains the default; an applicable Verified Launcher
policy can authorize the complete operation automatically. Exact UI labels remain
to be decided.
