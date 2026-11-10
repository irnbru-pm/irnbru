# Keep service state independent for each user

User services use user-owned configuration, databases, and logs outside `/opt/bru`, with independent instances for different users sharing the same installed executables. Package uninstall preserves this state; detect and report port conflicts rather than silently sharing another user's instance.

Service-state initialization must run separately from package post-install hooks, whose sandbox does not permit writes into user service state. Exact state locations and per-formula support remain implementation questions.
