# Endpoint Security entitlement request — draft, not submitted

Historical investigation, superseded by [immutable-generation updates](adr/history/0016-immutable-generation-updates.md). Endpoint Security is not being pursued for updates; no entitlement request is needed.

First check whether the developer account already has this capability. If it
does, create a dedicated development profile for the proof instead of submitting
a duplicate request. Do not add ES access to the credential-custody helper.

**Product:** Automic Vault

**Requested entitlement:** `com.apple.developer.endpoint-security.client`

**Initial purpose:** development and validation of execution coordination for
updates to a small catalog of managed command-line tools on macOS 27 and later.

**Proposed explanation for Apple:**

Automic Vault protects developer credentials and installs supported command-line
tools into protected, versioned locations. We are investigating an Endpoint
Security integration to coordinate updates with execution of those managed tools.
Our installer must refuse updates while a tool is running and prevent new launches
from racing an update. Process enumeration and advisory file locks do not provide
that guarantee.

The prototype would use execution authorization and process lifecycle events to
investigate a narrowly scoped barrier for our managed executable generations.
Policy enforcement would apply only to the managed catalog; unrelated executables
would not be blocked by our application policy. We do not intend to implement
general machine-wide application allowlisting. Credential custody remains in a
separate, unprivileged helper, and Endpoint Security would not grant access to
those credentials.

We intend to validate missed deadlines, event loss, already-authorized executions,
process identity, and guard/installer failure before enabling updates. If those
conditions cannot be handled safely, we will leave updates disabled rather than
weaken the invariant. The product uses Developer ID distribution.

**Before submission:** confirm the account's existing capability status and
Apple's current form fields. This draft does not assert a shipping ES component,
a proven barrier, or an already-approved entitlement. Submission contacts Apple
on the developer account's behalf and needs the user's instruction.

[Apple's system-extension entitlement request form](https://developer.apple.com/contact/request/system-extension/)
