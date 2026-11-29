# 0045: Package installation from the main app

Status: Accepted

The Packages toolbar offers an Install Package sheet for a single Homebrew core
formula name, with gh routed to the reviewed Isotope installation. The main app
uses its existing signed EngineService connection; it does not run an installer
or publish files itself.

Management sessions now enable the same package review mode as CLI sessions.
This admits general bottle installation through the app while retaining the
helper's concrete-plan review, authentication, connection/revision checks, and
privileged publication binding. Isotope installation also receives helper-side
review. Client-side name validation is only feedback; helper validation remains
authoritative. No credential authority is granted by installing a package.
