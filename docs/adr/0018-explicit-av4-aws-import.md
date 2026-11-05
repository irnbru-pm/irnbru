# Explicit AV4 AWS credential import

The AWS tool view offers an explicit import into AV5's private Keychain. AV4's
Data Protection Keychain cannot be read through a legacy Keychain ACL prompt.
AV5 does not acquire AV4's Keychain access group or modify AV4 credentials,
policies, or installations.

The menu helper invokes the signed AV4 command's existing approval-required FD
injection mode, naming only AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY. The
receiving target is the signed AV5 helper in a dedicated import mode. AV4 owns
the source selection and transfer approval; the working directory is `/`, not
the user's project. No policies or alternative Launcher-specific values are
imported as policy.

Secrets travel through anonymous pipes, never arguments, environment variables,
temporary files or diagnostic logs. The receiver returns only the supplied pair
over a private parent pipe and does not read AV5's Keychain. The management XPC
reply contains only success or an error. Both fields and the combined response
are bounded; an incomplete, cancelled or failed transfer writes nothing.

AV5 validates a long-lived pair and uses its existing authenticated credential
replacement path. Credential and machine-authentication revisions are checked
across the transfer. Concurrent import requests are rejected. Import grants no
runtime use permission: AV5's own AWS Authorization Policy remains in force.
