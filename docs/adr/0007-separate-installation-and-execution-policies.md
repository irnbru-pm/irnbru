# Separate installation and execution policies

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

This revises the earlier fresh-human-Approval-only installation policy in
ADR 0001. Fresh Approval remains the default; an applicable Verified Launcher
policy can authorize the complete operation automatically. Exact rule granularity
and UI labels remain to be decided.
