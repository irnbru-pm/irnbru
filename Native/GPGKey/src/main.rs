mod gpg;
use std::io::{Read, Write};
use base64::Engine;
use zeroize::{Zeroize, Zeroizing};
#[derive(serde::Deserialize)]
struct Request {
    operation: String,
    #[serde(default)] private_key: String,
    #[serde(default)] passphrase: String,
    #[serde(default)] payload: String,
    #[serde(default)] name: String,
    #[serde(default)] email: String,
}
impl Drop for Request { fn drop(&mut self) { self.private_key.zeroize(); self.passphrase.zeroize(); } }
fn run() -> Result<String, String> {
    let mut data = Zeroizing::new(Vec::new());
    std::io::stdin().take(24*1024*1024+1).read_to_end(&mut data).map_err(|_| "Read failed")?;
    if data.len() > 24*1024*1024 { return Err("Request too large".into()); }
    let request: Request = serde_json::from_slice(&data).map_err(|_| "Invalid request")?;
    if request.private_key.len() > 1024*1024 || request.passphrase.len() > 16384 { return Err("Credential too large".into()); }
    match request.operation.as_str() {
        "generate" => gpg::generate_signing_key(&request.name, &request.email),
        "public" => {
            // Check both key structure and passphrase before accepting custody.
            gpg::sign_openpgp(&request.private_key, &request.passphrase, b"IrnBru credential validation")?;
            gpg::public_key_from_private(&request.private_key)
        },
        "fingerprint" => {
            use pgp::composed::{Deserializable, SignedPublicKey};
            use pgp::types::KeyDetails;
            let armor = base64::engine::general_purpose::STANDARD.decode(&request.payload).map_err(|_| "Invalid payload")?;
            let (key, _) = SignedPublicKey::from_armor_single(armor.as_slice())
                .map_err(|_| "Invalid public key")?;
            Ok(key.fingerprint().as_bytes().iter().map(|b| format!("{b:02X}")).collect())
        },
        "sign" => {
            let payload = base64::engine::general_purpose::STANDARD.decode(&request.payload).map_err(|_| "Invalid payload")?;
            if payload.len() > 16*1024*1024 { return Err("Payload too large".into()); }
            gpg::sign_openpgp(&request.private_key, &request.passphrase, &payload)
        },
        _ => Err("Unsupported operation".into())
    }
}
fn main() {
    match run() {
        Ok(value) => { let value = Zeroizing::new(value); if std::io::stdout().write_all(value.as_bytes()).is_err() { std::process::exit(1); } },
        Err(_) => { eprintln!("OpenPGP key operation failed"); std::process::exit(1); }
    }
}
