# 0051: Import the default AWS config credential

The AWS Credentials page imports the long-lived access key pair from `[default]`
in `~/.aws/config`, replacing its AV4 import button. It does not execute credential
providers, search other files, select another profile, or import temporary tokens.
The user confirms replacement; the existing helper storage operation retains its
machine authentication and credential-revision checks. No authorization policy
changes are implied by importing a credential.

The app reads a bounded, user-owned regular file without following a final
symlink or accepting group/other write permissions. It submits the exact reviewed
snapshot through the existing authenticated management connection. Duplicate
sections/fields and incomplete or temporary credentials fail import.

Import copies rather than edits the source file. The confirmation explicitly says
that plaintext keys remain exposed until the user removes them. Managed AWS
profile resolution ignores static credential fields: they never enter the
resolved chain or the generated vendor config. Credential processes, ambient
providers, and unsupported profiles remain rejected. The protected provider
continues to supply all credentials, with the same operation approvals.
