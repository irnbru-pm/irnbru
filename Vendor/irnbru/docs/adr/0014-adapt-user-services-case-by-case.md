# Adapt user services case by case

Continue pursuing user-service compatibility rather than imposing a preselected service allowlist. Resolve configuration, data-directory, and initialization requirements case by case, preserving the boundary that service processes cannot write into `/opt/bru` and that each user's service state lives outside it.

`bru services` must clearly identify service support as experimental and ask users to report bugs. This notice does not replace accurate failure reporting or authorize weakening package ownership and sandbox restrictions.
