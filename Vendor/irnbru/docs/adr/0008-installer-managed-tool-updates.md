# Use the installer to update bru itself

The installation script handles both initial installation and updates to `bru`, with explicit elevation for privileged changes. Normal `bru` execution does not replace its own executable; the executable and its containing directory must be protected from ordinary-user replacement.

Check for a new tool version at most once per day and notify the user when an update is available, directing them to rerun the installer. The proposed version endpoint is `https://mxcl.dev/irnbru/VERSION`, and the proposed installer command is `curl https://mxcl.dev/bru/install.sh | sh`; these endpoints are design inputs, not verified published resources. Version checks are advisory and do not themselves authorize or perform updates.
