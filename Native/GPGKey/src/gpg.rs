use pgp::composed::{
    ArmorOptions, Deserializable, DetachedSignature, EncryptionCaps, KeyType,
    SecretKeyParamsBuilder, SignedSecretKey, SubkeyParamsBuilder,
};
use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::{Signature, SignatureType};
use pgp::types::{KeyDetails, Password};
use zeroize::Zeroizing;

pub(crate) fn sign_openpgp(
    armored_private_key: &str,
    passphrase: &str,
    payload: &[u8],
) -> Result<String, String> {
    let key_bytes = Zeroizing::new(armored_private_key.as_bytes().to_vec());
    let (key, _) = SignedSecretKey::from_armor_single(key_bytes.as_slice())
        .map_err(|error| format!("invalid OpenPGP private key: {error}"))?;
    key.verify_bindings()
        .map_err(|error| format!("OpenPGP private key bindings are invalid: {error}"))?;
    if !key.details.revocation_signatures.is_empty() {
        return Err("OpenPGP primary key is revoked".into());
    }
    let password = Password::from(passphrase);
    let signature = if let Some(subkey) = key.secret_subkeys.iter().find(|subkey| {
        subkey.key.algorithm().can_sign()
            && active_signing_binding(&subkey.signatures, subkey.key.created_at())
    }) {
        DetachedSignature::sign_binary_data(
            rand::thread_rng(),
            &subkey.key,
            &password,
            HashAlgorithm::Sha256,
            payload,
        )
    } else if key.primary_key.algorithm().can_sign() && active_primary_signing_binding(&key) {
        DetachedSignature::sign_binary_data(
            rand::thread_rng(),
            &key.primary_key,
            &password,
            HashAlgorithm::Sha256,
            payload,
        )
    } else {
        return Err("OpenPGP key has no active signing-capable primary key or subkey".into());
    }
    .map_err(|error| format!("OpenPGP signing failed: {error}"))?;
    signature
        .to_armored_string(ArmorOptions::default())
        .map_err(|error| format!("failed to encode OpenPGP signature: {error}"))
}

fn active_signing_binding(signatures: &[Signature], key_created: pgp::types::Timestamp) -> bool {
    if signatures
        .iter()
        .any(|signature| signature.typ() == Some(SignatureType::SubkeyRevocation))
    {
        return false;
    }
    signatures
        .iter()
        .filter(|signature| signature.typ() == Some(SignatureType::SubkeyBinding))
        .max_by_key(|signature| signature.created())
        .is_some_and(|signature| {
            signature.key_flags().sign()
                && signature_is_active(signature)
                && key_is_active(key_created, signature.key_expiration_time())
        })
}

fn active_primary_signing_binding(key: &SignedSecretKey) -> bool {
    key.details
        .direct_signatures
        .iter()
        .chain(key.details.users.iter().flat_map(|user| &user.signatures))
        .chain(
            key.details
                .user_attributes
                .iter()
                .flat_map(|attribute| &attribute.signatures),
        )
        .max_by_key(|signature| signature.created())
        .is_some_and(|signature| {
            signature.key_flags().sign()
                && signature_is_active(signature)
                && key_is_active(
                    key.primary_key.created_at(),
                    signature.key_expiration_time(),
                )
        })
}

fn signature_is_active(signature: &Signature) -> bool {
    match (signature.created(), signature.signature_expiration_time()) {
        (_, None) => true,
        (_, Some(lifetime)) if lifetime.as_secs() == 0 => true,
        (Some(created), Some(lifetime)) => std::time::SystemTime::from(created)
            .checked_add(lifetime.into())
            .is_some_and(|expires| expires > std::time::SystemTime::now()),
        (None, Some(_)) => false,
    }
}

fn key_is_active(created: pgp::types::Timestamp, lifetime: Option<pgp::types::Duration>) -> bool {
    match lifetime {
        None => true,
        Some(lifetime) if lifetime.as_secs() == 0 => true,
        Some(lifetime) => std::time::SystemTime::from(created)
            .checked_add(lifetime.into())
            .is_some_and(|expires| expires > std::time::SystemTime::now()),
    }
}

pub(crate) fn public_key_from_private(armored_private_key: &str) -> Result<String, String> {
    let key_bytes = Zeroizing::new(armored_private_key.as_bytes().to_vec());
    let (key, _) = SignedSecretKey::from_armor_single(key_bytes.as_slice())
        .map_err(|error| format!("invalid OpenPGP private key: {error}"))?;
    key.verify_bindings()
        .map_err(|error| format!("OpenPGP private key bindings are invalid: {error}"))?;
    key.to_public_key()
        .to_armored_string(ArmorOptions::default())
        .map_err(|error| format!("failed to encode OpenPGP public key: {error}"))
}

pub(crate) fn generate_signing_key(name: &str, email: &str) -> Result<String, String> {
    let name = name.trim();
    let email = email.trim();
    if name.is_empty()
        || name.len() > 200
        || name
            .chars()
            .any(|character| character.is_control() || matches!(character, '<' | '>'))
    {
        return Err("GPG key name is invalid".into());
    }
    let email_parts = email.split_once('@');
    if email.is_empty()
        || email.len() > 254
        || email.matches('@').count() != 1
        || email_parts.is_none_or(|(local, domain)| local.is_empty() || domain.is_empty())
        || email
            .chars()
            .any(|character| character.is_whitespace() || matches!(character, '<' | '>'))
    {
        return Err("GPG key email is invalid".into());
    }

    let mut signing_subkey = SubkeyParamsBuilder::default();
    signing_subkey
        .key_type(KeyType::Ed25519Legacy)
        .can_sign(true)
        .can_encrypt(EncryptionCaps::None)
        .can_authenticate(false);
    let mut parameters = SecretKeyParamsBuilder::default();
    parameters
        .key_type(KeyType::Ed25519Legacy)
        .can_certify(true)
        .can_sign(false)
        .can_encrypt(EncryptionCaps::None)
        .primary_user_id(format!("{name} <{email}>").into())
        .subkeys(vec![signing_subkey.build().map_err(|error| {
            format!("failed to configure GPG signing key: {error}")
        })?]);
    parameters
        .build()
        .map_err(|error| format!("failed to configure GPG signing key: {error}"))?
        .generate(rand::thread_rng())
        .map_err(|error| format!("failed to generate GPG signing key: {error}"))?
        .to_armored_string(ArmorOptions::default())
        .map_err(|error| format!("failed to encode GPG signing key: {error}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;
    use std::os::unix::fs::PermissionsExt;
    use std::process::Command;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("av-gpg-{label}-{}-{nanos}", std::process::id()))
    }

    fn signing_key() -> SignedSecretKey {
        let mut signing_subkey = SubkeyParamsBuilder::default();
        signing_subkey
            .key_type(KeyType::Ed25519Legacy)
            .can_sign(true)
            .can_encrypt(EncryptionCaps::None)
            .can_authenticate(false);
        let mut parameters = SecretKeyParamsBuilder::default();
        parameters
            .key_type(KeyType::Ed25519Legacy)
            .can_certify(true)
            .can_sign(false)
            .can_encrypt(EncryptionCaps::None)
            .primary_user_id("av-gpg test <av-gpg@example.invalid>".into())
            .subkeys(vec![signing_subkey.build().unwrap()]);
        parameters
            .build()
            .unwrap()
            .generate(rand::thread_rng())
            .unwrap()
    }

    #[test]
    fn signs_with_an_explicit_signing_subkey() {
        let key = signing_key();
        let armored = key.to_armored_string(ArmorOptions::default()).unwrap();
        let payload = b"tree 0000000000000000000000000000000000000000\n\nav-gpg test\n";

        let signature = sign_openpgp(&armored, "", payload).unwrap();
        let (signature, _) = DetachedSignature::from_armor_single(signature.as_bytes()).unwrap();
        signature
            .verify(&key.secret_subkeys[0].key.public_key(), payload)
            .unwrap();
    }

    #[test]
    fn generates_a_github_compatible_signing_key() {
        let private_key = generate_signing_key("Automic Vault Agent", "agent@example.com").unwrap();
        let public_key = public_key_from_private(&private_key).unwrap();
        let payload = b"generated signing key";

        assert!(private_key.contains("BEGIN PGP PRIVATE KEY BLOCK"));
        assert!(public_key.contains("BEGIN PGP PUBLIC KEY BLOCK"));
        assert!(!public_key.contains("PRIVATE KEY"));
        assert!(sign_openpgp(&private_key, "", payload).is_ok());
    }

    #[test]
    fn rejects_unsafe_generated_key_user_ids() {
        assert!(generate_signing_key("Name\nInjected", "agent@example.com").is_err());
        assert!(generate_signing_key("Agent", "not-an-email").is_err());
        assert!(generate_signing_key("Agent", "@example.com").is_err());
        assert!(generate_signing_key("Agent", "agent@").is_err());
    }

    #[test]
    fn creates_a_signature_that_gnupg_can_verify() {
        if Command::new("gpg").arg("--version").output().is_err() {
            eprintln!("skipping GnuPG interoperability test: gpg is unavailable");
            return;
        }

        let home = temp_dir("gnupg");
        fs::create_dir_all(&home).unwrap();
        fs::set_permissions(&home, fs::Permissions::from_mode(0o700)).unwrap();
        let key = signing_key();
        let private_key = key.to_armored_string(ArmorOptions::default()).unwrap();
        let public_key = key
            .to_public_key()
            .to_armored_string(ArmorOptions::default())
            .unwrap();
        let public_key_path = home.join("public-key.asc");
        fs::write(&public_key_path, public_key).unwrap();
        let _imported = Command::new("gpg")
            .args(["--batch", "--homedir"])
            .arg(&home)
            .arg("--import")
            .arg(&public_key_path)
            .status()
            .unwrap();
        let payload = b"tree 0000000000000000000000000000000000000000\n\nav-gpg test\n";
        let signature = sign_openpgp(&private_key, "", payload).unwrap();

        let payload_path = home.join("payload");
        let signature_path = home.join("payload.asc");
        fs::write(&payload_path, payload).unwrap();
        fs::write(&signature_path, signature).unwrap();
        let verified = Command::new("gpg")
            .args(["--batch", "--homedir"])
            .arg(&home)
            .args(["--verify"])
            .arg(signature_path)
            .arg(payload_path)
            .status()
            .unwrap();
        assert!(verified.success());
        fs::remove_dir_all(home).unwrap();
    }
}
