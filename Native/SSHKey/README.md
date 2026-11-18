# IrnBru SSH key processor

Extracted from av4's `src/cli/ssh_agent.rs`: OpenSSH key decoding, bounded bcrypt
work, Ed25519/ECDSA signing, and authentication-only packet validation. The helper
invokes this signed child over private pipes. It has no Keychain entitlement,
socket, policy store, network access path, or authorization role.

`cargo test --manifest-path Native/SSHKey/Cargo.toml` runs the ported protocol and
cryptographic tests. Package with Developer ID and Hardened Runtime; never run an
unsigned fallback in the app.

File-backed credentials set `require_encrypted`: plaintext keys and empty
passphrases are rejected even if discovery metadata claimed support. Decryption
verifies the internal private/public pair; signing additionally matches the exact
requested public key. Legacy custody requests retain their original format.
