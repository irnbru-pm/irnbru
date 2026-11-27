# File-backed SSH keys and protected passphrases

IrnBru keeps new SSH private keys in the user's existing `~/.ssh` files and
stores only their passphrases in its private Data Protection Keychain. It never
rewrites the key file or another agent’s state. Enabling/disabling manages
SSH client routing under [ADR 0050](0050-ssh-agent-client-configuration.md). This replaces
new private-key import/generation from ADR 0019; its authentication-only protocol,
Verified Launcher attribution, per-key gates and signature-release checks remain.

The SSH screen lists discovered keys, support status and saved-passphrase status.
Initially support encrypted Ed25519 and ECDSA OpenSSH keys directly inside
`~/.ssh`. Reject plaintext keys, unsupported algorithms/encryption, symlinks,
nonregular files, unsafe ownership/permissions and oversized files. Discovery is
bounded to 128 directory entries plus enrolled paths and reads off the UI actor.
An encrypted-file header is only advisory discovery metadata, never authority.
The signed, hardened key processor decrypts and verifies the actual public-key
identity before enrollment and signing; bcrypt work remains bounded.

Enrollment binds an absolute path, public-key fingerprint and encrypted-file
SHA256 to a protected metadata record. Read using a no-follow directory/file
descriptor and bound the data read. Each authentication operation loads these
exact encrypted bytes and applies the authorized passphrase only inside
helper-owned processes. The helper verifies the processor's live identity before
sending private material over its anonymous pipe. No passphrase is sent to SSH,
another agent, environment variables, command-line arguments or disk.

Recheck the enrolled file before requesting authority and before returning a
signature. Missing/changed/unencrypted files become unavailable; any file-byte
change requires passphrase import again. Re-enrolling the same path and verified
public key preserves its gate; a different key or migration from legacy custody
creates fresh gate identity. Passphrase updates create a new credential revision.
Existing policy, machine-authentication, execution, socket and script revalidation
still gates signature release. The file can change after release, but cannot
change the key or payload of that already-authorized signature.

Configuration version 3 reads previous catalogs but older binaries reject new
catalogs rather than interpreting passphrases as private-key credentials. Existing
custody keys remain explicitly labeled legacy entries and keep working until
migrated or removed. Migration removes their active enrollment but retains their
original Keychain private-key item as a recovery copy; it must never silently
throw away the only private key. These retained items are not advertised or used
by the agent. Explicit removal of an active legacy key still warns about deletion.
New enrollment creates no private-key item. Removing a file-backed enrollment
removes only its passphrase and metadata, never the key file.

Encrypted files remain copyable and subject to offline passphrase guessing.
IrnBru does not claim to prevent use through another agent or a separately known
passphrase. This is protected passphrase custody and authorized SSH signing,
not exclusive machine-wide ownership of every use of the key.

## Deferred

Offer an explicit migration that stores the private key in Keychain and replaces
its original file with a compatible public-key reference/stub. Design recovery,
SSH IdentityFile compatibility, atomic replacement and backup verification first.
Do not create stubs or move private keys in this increment.
