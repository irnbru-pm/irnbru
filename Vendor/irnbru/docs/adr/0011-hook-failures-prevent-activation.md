# Do not activate packages with failed post-install hooks

A failed post-install hook prevents activation of that package and preserves the previously active version during upgrades. Report the failure, including the blocked operation when available, rather than presenting an incomplete installation as successful.

Successful dependency installations may remain. This is a per-package activation guarantee, not an all-or-nothing transaction across the dependency tree or a promise to undo arbitrary hook side effects.
