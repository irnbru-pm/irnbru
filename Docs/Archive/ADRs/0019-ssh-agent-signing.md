# SSH Agent Gate in AV5

New key enrollment is superseded by [ADR 0049](../../adr/0049-file-backed-ssh-keys.md):
encrypted files stay in `~/.ssh`; only passphrases enter protected custody.
Existing legacy private-key entries remain supported.

The menu helper owns an optional SSH agent on a separate AV5 Unix socket. It
starts disabled. Enabling now manages SSH client routing as specified in
[ADR 0050](../../adr/0050-ssh-agent-client-configuration.md); it does not stop AV4’s agent. Each named credential has an independent
Authorization Gate, initially Approval Required; Allow Authentication delegates
remote authentication (including access that permits writes), never Read Only.
Renaming preserves identity. Removing and adding a key creates fresh identity.

Reuse AV4's OpenSSH credential JSON and reviewed Rust key handling: Ed25519 and
ECDSA, bounded bcrypt decryption, ordinary and host-bound SSH public-key
authentication only. A signed, hardened, unentitled child validates packets,
derives public keys and signs. Private material moves over helper-owned anonymous
pipes, never arguments, environment variables or files. Clients receive public
keys and signatures only. Key mutation and generic SSHSIG signing over the agent
protocol are rejected. The child has no Keychain access or policy authority.

The helper binds the kernel socket peer's UID, audit session, PID version and
start time, command, working directory and original live ancestry. The client
cannot authorize itself. Applying a launcher grant requires an eligible live ancestor.
Without a verified launcher, a valid authentication request requires one-time user approval.
The effective launcher selects the allow and deny
boundaries as described in ADR 0009. Detached provenance and temporary write grants
do not authorize SSH signatures. Shared or forwarded sockets retain attribution
to the local peer; no destination restriction is claimed.

Approval binds the immutable packet's payload and public-key digests, selected
credential revision, gate revision, configuration generation and machine
settings. Socket, execution and configuration validation participates in the
existing approval transaction before combined policy commits. Revalidate after
signing before returning the signature. Cancellation, disabling, key removal,
policy changes and helper shutdown fail closed. No private credential leaves
helper-owned custody as a management IPC reply or socket reply.

The socket directory is private, with an exclusive no-follow lock and bounded
connections/packets/timeouts. POSIX read workers are kept outside Swift's
cooperative executor so slow clients and approval waits do not block the UI.
