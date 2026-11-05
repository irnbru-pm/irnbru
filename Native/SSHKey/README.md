# AV5 SSH key processor

Extracted from av4's `src/cli/ssh_agent.rs`: OpenSSH key decoding, bounded bcrypt
work, Ed25519/ECDSA signing, and authentication-only packet validation. The helper
invokes this signed child over private pipes. It has no Keychain entitlement,
socket, policy store, network access path, or authorization role.

`cargo test --manifest-path Native/SSHKey/Cargo.toml` runs the ported protocol and
cryptographic tests. Package with Developer ID and Hardened Runtime; never run an
unsigned fallback in the app.
