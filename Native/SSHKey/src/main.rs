use signature::Signer;
use ssh_key::{Algorithm, PrivateKey, PublicKey};
use std::io::{Read, Write};
use zeroize::{Zeroize, Zeroizing};
const MAX_PACKET: usize = 256 * 1024;
const MAX_CREDENTIAL: u64 = 1024 * 1024;
const FAILURE: &[u8] = &[5];
#[derive(serde::Deserialize, serde::Serialize)]
struct Credential {
    private_key: String,
    passphrase: String,
    #[serde(default)]
    require_encrypted: bool,
}
impl Drop for Credential {
    fn drop(&mut self) {
        self.private_key.zeroize();
        self.passphrase.zeroize();
    }
}

fn decode_credential(value: &str) -> Result<PrivateKey, String> {
    if value.len() as u64 > MAX_CREDENTIAL {
        return Err("SSH credential exceeds 1 MiB".into());
    }
    let credential: Credential =
        serde_json::from_str(value).map_err(|_| "Invalid SSH credential")?;
    let key = PrivateKey::from_openssh(&credential.private_key)
        .map_err(|_| "Invalid OpenSSH private key")?;
    if credential.require_encrypted && (!key.is_encrypted() || credential.passphrase.is_empty()) {
        return Err("Encrypted key and passphrase required".into());
    }
    if matches!(key.kdf(), ssh_key::Kdf::Bcrypt { rounds, .. } if *rounds > 1024) {
        return Err("SSH key decryption exceeds the supported KDF cost (1024 rounds)".into());
    }
    let key = if key.is_encrypted() {
        key.decrypt(&credential.passphrase)
            .map_err(|_| "Could not decrypt the SSH private key")?
    } else {
        key
    };
    match key.algorithm() {
        Algorithm::Ed25519 | Algorithm::Ecdsa { .. } => Ok(key),
        _ => Err("Use an Ed25519 or ECDSA OpenSSH private key".into()),
    }
}

fn string(out: &mut Vec<u8>, value: &[u8]) {
    out.extend_from_slice(&(value.len() as u32).to_be_bytes());
    out.extend_from_slice(value);
}
fn take<'a>(input: &mut &'a [u8], size: usize) -> Result<&'a [u8], String> {
    if size > input.len() {
        return Err("Truncated SSH message".into());
    }
    let (value, rest) = input.split_at(size);
    *input = rest;
    Ok(value)
}
fn uint(input: &mut &[u8]) -> Result<u32, String> {
    Ok(u32::from_be_bytes(take(input, 4)?.try_into().unwrap()))
}
fn field<'a>(input: &mut &'a [u8]) -> Result<&'a [u8], String> {
    let size = uint(input)? as usize;
    take(input, size)
}
fn digest(value: &[u8]) -> String {
    ring::digest::digest(&ring::digest::SHA256, value)
        .as_ref()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

// Limit this gate to SSH public-key authentication, never generic SSHSIG signing.
fn authentication(payload: &[u8], key: &[u8], algorithm: &str) -> Result<(), String> {
    let mut input = payload;
    if !(16..=64).contains(&field(&mut input)?.len())
        || take(&mut input, 1)? != [50]
        || field(&mut input)?.is_empty()
        || field(&mut input)? != b"ssh-connection"
    {
        return Err("Only SSH public-key authentication is supported".into());
    }
    let host_bound = match field(&mut input)? {
        b"publickey" => false,
        b"publickey-hostbound-v00@openssh.com" => true,
        _ => return Err("Unsupported SSH authentication method".into()),
    };
    if take(&mut input, 1)? != [1]
        || field(&mut input)? != algorithm.as_bytes()
        || field(&mut input)? != key
    {
        return Err("Invalid SSH authentication request".into());
    }
    if host_bound {
        let host = field(&mut input)?;
        // Structural validation only; destination policy remains the SSH client's responsibility.
        if PublicKey::from_bytes(host).is_err()
            && !matches!(
                ssh_key::Certificate::from_bytes(host).map(|cert| cert.cert_type()),
                Ok(ssh_key::certificate::CertType::Host)
            )
        {
            return Err("Invalid SSH server host key".into());
        }
    }
    if !input.is_empty() {
        return Err("Trailing SSH authentication data".into());
    }
    Ok(())
}

fn respond(
    packet: &[u8],
    mut authorize: impl FnMut(
        Vec<String>,
        bool,
    ) -> Result<std::collections::BTreeMap<String, String>, String>,
) -> Result<Vec<u8>, String> {
    if packet.len() > MAX_PACKET {
        return Err("SSH message too large".into());
    }
    if packet == [11] {
        let values = authorize(vec![], false)?;
        let publics: Vec<String> = if let Some(catalog) = values.get("public_keys") {
            serde_json::from_str(catalog).map_err(|_| "Invalid SSH key catalog")?
        } else {
            // Support the original single-key app during an upgrade.
            vec![
                values
                    .get("public_key")
                    .ok_or("SSH agent is not configured")?
                    .clone(),
            ]
        };
        if publics.is_empty() || publics.len() > 32 {
            return Err("Invalid SSH key catalog size".into());
        }
        let mut response = vec![12];
        response.extend_from_slice(&(publics.len() as u32).to_be_bytes());
        let mut seen = std::collections::BTreeSet::new();
        for public in publics {
            let key = PublicKey::from_openssh(&public).map_err(|_| "Invalid public key")?;
            let blob = key.to_bytes().map_err(|e| e.to_string())?;
            if !seen.insert(blob.clone()) {
                return Err("Duplicate SSH key".into());
            }
            string(&mut response, &blob);
            string(&mut response, b"Automic Vault");
        }
        return Ok(response);
    }
    if packet.first() != Some(&13) {
        return Ok(FAILURE.to_vec());
    }
    let mut input = &packet[1..];
    let key_blob = field(&mut input)?;
    let payload = field(&mut input)?;
    let flags = uint(&mut input)?;
    if !input.is_empty() {
        return Err("Trailing SSH message data".into());
    }
    let public = PublicKey::from_bytes(key_blob).map_err(|_| "Invalid SSH public key")?;
    let algorithm = match (public.algorithm(), flags) {
        (Algorithm::Ed25519, 0) => "ssh-ed25519".to_string(),
        (Algorithm::Ecdsa { .. }, 0) => public.algorithm().to_string(),
        _ => return Err("Unsupported SSH signature algorithm or flags".into()),
    };
    authentication(payload, key_blob, &algorithm)?;
    let mut values = authorize(
        vec![
            format!("payload-sha256={}", digest(payload)),
            format!("public-key-sha256={}", digest(key_blob)),
            format!("signature-flags={flags}"),
        ],
        true,
    )?;
    let credential = Zeroizing::new(values.remove("AV_SSH_CREDENTIAL").unwrap_or_default());
    values.values_mut().for_each(Zeroize::zeroize);
    let key = decode_credential(&credential)?;
    if key.public_key().key_data() != public.key_data() {
        return Err("SSH credential changed".into());
    }
    let signature: ssh_key::Signature = key.try_sign(payload).map_err(|_| "SSH signing failed")?;
    if signature.algorithm().to_string() != algorithm {
        return Err("Unexpected SSH signature algorithm".into());
    }
    let mut blob = Vec::new();
    string(&mut blob, algorithm.as_bytes());
    string(&mut blob, signature.as_bytes());
    let mut response = vec![14];
    string(&mut response, &blob);
    Ok(response)
}
fn inspect(packet: &[u8]) -> Result<Vec<String>, String> {
    let mut metadata = None;
    let _ = respond(packet, |args, signing| {
        if signing {
            metadata = Some(args);
        }
        Err("inspection only".into())
    });
    metadata.ok_or("Unsupported SSH authentication request".into())
}

#[derive(serde::Deserialize)]
struct Request {
    operation: String,
    #[serde(default)]
    credential: String,
    #[serde(default)]
    packet: Vec<u8>,
}
impl Drop for Request {
    fn drop(&mut self) {
        self.credential.zeroize();
    }
}
fn generate() -> Result<Vec<u8>, String> {
    let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519)
        .map_err(|_| "Key generation failed")?;
    let credential = Credential {
        private_key: key
            .to_openssh(Default::default())
            .map_err(|_| "Encoding failed")?
            .to_string(),
        passphrase: String::new(),
        require_encrypted: false,
    };
    serde_json::to_vec(&credential).map_err(|_| "Encoding failed".into())
}
fn run() -> Result<Vec<u8>, String> {
    let mut input = Zeroizing::new(Vec::new());
    std::io::stdin()
        .take(2 * MAX_CREDENTIAL + 1)
        .read_to_end(&mut input)
        .map_err(|_| "Read failed")?;
    if input.len() as u64 > 2 * MAX_CREDENTIAL {
        return Err("Input too large".into());
    }
    let request: Request = serde_json::from_slice(&input).map_err(|_| "Invalid request")?;
    match request.operation.as_str() {
        "inspect" => {
            serde_json::to_vec(&inspect(&request.packet)?).map_err(|_| "Encoding failed".into())
        }
        "public" => Ok(decode_credential(&request.credential)?
            .public_key()
            .to_openssh()
            .map_err(|_| "Invalid key")?
            .into_bytes()),
        "generate" => generate(),
        "sign" => respond(&request.packet, |_, signing| {
            if !signing {
                return Err("Signing request required".into());
            }
            Ok([("AV_SSH_CREDENTIAL".into(), request.credential.clone())].into())
        }),
        _ => Err("Unsupported operation".into()),
    }
}
fn main() {
    match run() {
        Ok(output) => {
            let output = Zeroizing::new(output);
            if std::io::stdout().write_all(&output).is_err() {
                std::process::exit(1);
            }
        }
        Err(_) => {
            eprintln!("SSH key operation failed");
            std::process::exit(1);
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use signature::Verifier;

    fn request(key: &PrivateKey) -> (Vec<u8>, Vec<u8>) {
        request_with_host(key, None)
    }
    fn request_with_host(key: &PrivateKey, host: Option<&[u8]>) -> (Vec<u8>, Vec<u8>) {
        let blob = key.public_key().to_bytes().unwrap();
        let mut payload = Vec::new();
        string(&mut payload, &[7; 32]);
        payload.push(50);
        string(&mut payload, b"git");
        string(&mut payload, b"ssh-connection");
        string(
            &mut payload,
            if host.is_some() {
                b"publickey-hostbound-v00@openssh.com"
            } else {
                b"publickey"
            },
        );
        payload.push(1);
        string(&mut payload, key.algorithm().as_str().as_bytes());
        string(&mut payload, &blob);
        if let Some(host) = host {
            string(&mut payload, host);
        }
        let mut packet = vec![13];
        string(&mut packet, &blob);
        string(&mut packet, &payload);
        packet.extend_from_slice(&0u32.to_be_bytes());
        (packet, payload)
    }
    #[test]
    fn file_backed_credentials_require_encryption_and_verify_decrypted_identity() {
        let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let encrypted = key.encrypt(&mut rand::rngs::OsRng, "fixture").unwrap();
        let value = |private: &PrivateKey, passphrase: &str| serde_json::json!({
            "private_key": private.to_openssh(Default::default()).unwrap().as_str(),
            "passphrase": passphrase, "require_encrypted": true
        }).to_string();
        assert!(decode_credential(&value(&key, "fixture")).is_err());
        assert!(decode_credential(&value(&encrypted, "")).is_err());
        assert!(decode_credential(&value(&encrypted, "wrong")).is_err());
        assert_eq!(decode_credential(&value(&encrypted, "fixture")).unwrap().public_key(), key.public_key());
        let (packet, payload) = request(&key);
        let response = respond(&packet, |_, _| Ok([("AV_SSH_CREDENTIAL".into(), value(&encrypted, "fixture"))].into())).unwrap();
        let mut input = &response[1..];
        let mut blob = field(&mut input).unwrap();
        assert_eq!(field(&mut blob).unwrap(), b"ssh-ed25519");
        let signature = ssh_key::Signature::new(Algorithm::Ed25519, field(&mut blob).unwrap().to_vec()).unwrap();
        Verifier::verify(key.public_key(), &payload, &signature).unwrap();
        let other = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let other = other.encrypt(&mut rand::rngs::OsRng, "fixture").unwrap();
        assert!(respond(&packet, |_, _| Ok([("AV_SSH_CREDENTIAL".into(), value(&other, "fixture"))].into())).is_err());
    }

    #[test]
    fn host_bound_authentication_signs_the_complete_payload() {
        let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let host = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let host_blob = host.public_key().to_bytes().unwrap();
        let (packet, payload) = request_with_host(&key, Some(&host_blob));
        let value = serde_json::json!({"private_key": key.to_openssh(Default::default()).unwrap().as_str(), "passphrase": ""}).to_string();
        let response = respond(&packet, |args, signing| {
            assert!(signing);
            assert_eq!(args[0], format!("payload-sha256={}", digest(&payload)));
            Ok([("AV_SSH_CREDENTIAL".into(), value.clone())].into())
        })
        .unwrap();
        assert_eq!(response[0], 14);
        let mut input = &response[1..];
        let mut blob = field(&mut input).unwrap();
        assert_eq!(field(&mut blob).unwrap(), b"ssh-ed25519");
        let signature =
            ssh_key::Signature::new(Algorithm::Ed25519, field(&mut blob).unwrap().to_vec())
                .unwrap();
        Verifier::verify(key.public_key(), &payload, &signature).unwrap();
        let (_, changed_host) =
            request_with_host(&key, Some(&key.public_key().to_bytes().unwrap()));
        assert!(Verifier::verify(key.public_key(), &changed_host, &signature).is_err());
        for host in [b"".as_slice(), b"invalid host key"] {
            let (packet, _) = request_with_host(&key, Some(host));
            assert!(respond(&packet, |_, _| panic!("malformed host key authorized")).is_err());
        }
        for cert_type in [
            ssh_key::certificate::CertType::Host,
            ssh_key::certificate::CertType::User,
        ] {
            let mut builder =
                ssh_key::certificate::Builder::new(vec![0; 16], host.public_key(), 0, 60).unwrap();
            builder
                .cert_type(cert_type)
                .unwrap()
                .valid_principal("fixture")
                .unwrap();
            let certificate = builder.sign(&host).unwrap().to_bytes().unwrap();
            let (_, payload) = request_with_host(&key, Some(&certificate));
            assert_eq!(
                authentication(
                    &payload,
                    &key.public_key().to_bytes().unwrap(),
                    "ssh-ed25519"
                )
                .is_ok(),
                cert_type == ssh_key::certificate::CertType::Host
            );
        }
        for end in 0..payload.len() {
            assert!(
                authentication(
                    &payload[..end],
                    &key.public_key().to_bytes().unwrap(),
                    "ssh-ed25519"
                )
                .is_err()
            );
        }
        let mut trailing = payload;
        trailing.push(0);
        assert!(
            authentication(
                &trailing,
                &key.public_key().to_bytes().unwrap(),
                "ssh-ed25519"
            )
            .is_err()
        );
    }

    #[test]
    fn authentication_signature_binds_payload_and_key_and_verifies() {
        let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let (packet, payload) = request(&key);
        let value = serde_json::json!({"private_key": key.to_openssh(Default::default()).unwrap().as_str(), "passphrase": ""}).to_string();
        let response = respond(&packet, |args, signing| {
            assert!(signing);
            assert_eq!(args[0], format!("payload-sha256={}", digest(&payload)));
            assert_eq!(
                args[1],
                format!(
                    "public-key-sha256={}",
                    digest(&key.public_key().to_bytes().unwrap())
                )
            );
            Ok([("AV_SSH_CREDENTIAL".into(), value.clone())].into())
        })
        .unwrap();
        assert_eq!(response[0], 14);
        let mut input = &response[1..];
        let mut blob = field(&mut input).unwrap();
        assert_eq!(field(&mut blob).unwrap(), b"ssh-ed25519");
        let signature =
            ssh_key::Signature::new(Algorithm::Ed25519, field(&mut blob).unwrap().to_vec())
                .unwrap();
        Verifier::verify(key.public_key(), &payload, &signature).unwrap();
        assert!(respond(&packet, |_, _| Err("denied".into())).is_err());
    }
    #[test]
    fn all_supported_keys_sign_and_mismatched_credentials_fail() {
        for algorithm in [
            Algorithm::Ed25519,
            Algorithm::Ecdsa {
                curve: ssh_key::EcdsaCurve::NistP256,
            },
            Algorithm::Ecdsa {
                curve: ssh_key::EcdsaCurve::NistP384,
            },
            Algorithm::Ecdsa {
                curve: ssh_key::EcdsaCurve::NistP521,
            },
        ] {
            let key = PrivateKey::random(&mut rand::rngs::OsRng, algorithm.clone()).unwrap();
            let (packet, payload) = request(&key);
            let value = serde_json::json!({"private_key": key.to_openssh(Default::default()).unwrap().as_str(), "passphrase": ""}).to_string();
            let response = respond(&packet, |_, _| {
                Ok([("AV_SSH_CREDENTIAL".into(), value.clone())].into())
            })
            .unwrap();
            let mut input = &response[1..];
            let mut blob = field(&mut input).unwrap();
            assert_eq!(field(&mut blob).unwrap(), algorithm.as_str().as_bytes());
            let signature =
                ssh_key::Signature::new(algorithm, field(&mut blob).unwrap().to_vec()).unwrap();
            Verifier::verify(key.public_key(), &payload, &signature).unwrap();
            let different = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
            let wrong = serde_json::json!({"private_key": different.to_openssh(Default::default()).unwrap().as_str(), "passphrase": ""}).to_string();
            assert!(
                respond(&packet, |_, _| Ok([(
                    "AV_SSH_CREDENTIAL".into(),
                    wrong.clone()
                )]
                .into()))
                .is_err()
            );
        }
    }

    #[test]
    fn listing_never_requests_private_material() {
        let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let response = respond(&[11], |args, signing| {
            assert!(args.is_empty());
            assert!(!signing);
            Ok([("public_key".into(), key.public_key().to_openssh().unwrap())].into())
        })
        .unwrap();
        assert_eq!(response[0], 12);
        let mut input = &response[1..];
        assert_eq!(uint(&mut input).unwrap(), 1);
        assert_eq!(
            field(&mut input).unwrap(),
            key.public_key().to_bytes().unwrap()
        );
        assert_eq!(field(&mut input).unwrap(), b"Automic Vault");
        assert!(input.is_empty());
    }

    #[test]
    fn enumerates_multiple_public_keys_without_signing_or_private_material() {
        let keys: Vec<_> = (0..2)
            .map(|_| PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap())
            .collect();
        let publics: Vec<_> = keys
            .iter()
            .map(|key| key.public_key().to_openssh().unwrap())
            .collect();
        let catalog = serde_json::to_string(&publics).unwrap();
        let response = respond(&[11], |args, signing| {
            assert!(args.is_empty());
            assert!(!signing);
            Ok([("public_keys".into(), catalog.clone())].into())
        })
        .unwrap();
        let mut input = &response[1..];
        assert_eq!(uint(&mut input).unwrap(), 2);
        for key in keys {
            assert_eq!(
                field(&mut input).unwrap(),
                key.public_key().to_bytes().unwrap()
            );
            assert_eq!(field(&mut input).unwrap(), b"Automic Vault");
        }
        assert!(input.is_empty());
        for invalid in [
            "[]".to_string(),
            "bad".to_string(),
            serde_json::to_string(&vec![publics[0].clone(); 2]).unwrap(),
            serde_json::to_string(&vec![publics[0].clone(); 33]).unwrap(),
        ] {
            assert!(
                respond(&[11], |_, _| Ok(
                    [("public_keys".into(), invalid.clone())].into()
                ))
                .is_err()
            );
        }
    }

    #[test]
    fn generates_ed25519_credentials_that_can_authenticate() {
        let output = generate().unwrap();
        let value = Zeroizing::new(String::from_utf8(output).unwrap());
        let key = decode_credential(&value).unwrap();
        assert_eq!(key.algorithm(), Algorithm::Ed25519);
        let (packet, payload) = request(&key);
        let response = respond(&packet, |_, signing| {
            assert!(signing);
            Ok([("AV_SSH_CREDENTIAL".into(), value.to_string())].into())
        })
        .unwrap();
        let mut input = &response[1..];
        let mut blob = field(&mut input).unwrap();
        assert_eq!(field(&mut blob).unwrap(), b"ssh-ed25519");
        let signature =
            ssh_key::Signature::new(Algorithm::Ed25519, field(&mut blob).unwrap().to_vec())
                .unwrap();
        Verifier::verify(key.public_key(), &payload, &signature).unwrap();
    }

    #[test]
    fn malformed_and_unsupported_requests_never_authorize() {
        let key = PrivateKey::random(&mut rand::rngs::OsRng, Algorithm::Ed25519).unwrap();
        let (packet, _) = request(&key);
        for end in 0..packet.len() {
            let _ = respond(&packet[..end], |_, _| {
                panic!("truncated message authorized")
            });
        }
        let mut trailing = packet.clone();
        trailing.push(0);
        assert!(respond(&trailing, |_, _| panic!()).is_err());
        let mut flags = packet;
        *flags.last_mut().unwrap() = 1;
        assert!(respond(&flags, |_, _| panic!()).is_err());
        for opcode in [17, 18, 19, 20, 22, 23, 25, 26, 27] {
            assert_eq!(respond(&[opcode], |_, _| panic!()).unwrap(), FAILURE);
        }
        assert!(authentication(b"SSHSIG arbitrary signing", b"", "ssh-ed25519").is_err());
    }
}
