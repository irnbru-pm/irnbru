//! Shared package names, receipts and tool proxy requests. No network or resolver.
pub mod cargo_tool;
pub mod go;
pub mod rustup;
pub mod inventory;
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
pub fn hash(bytes: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// Accept bare core names only, before they reach URL or filesystem code.
pub fn core_name(name: &str) -> std::result::Result<(), String> {
    if name.is_empty()
        || !name.as_bytes()[0].is_ascii_lowercase() && !name.as_bytes()[0].is_ascii_digit()
        || !name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"+-.@_".contains(&b))
        || name.contains("..")
    {
        return Err(format!(
            "{name:?}: expected a bare Homebrew core formula name"
        ));
    }
    Ok(())
}

pub fn component(value: &str) -> std::result::Result<(), String> {
    if value.is_empty()
        || value.starts_with('.')
        || value.contains("..")
        || !value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._+-@".contains(&b))
    {
        return Err(format!("unsafe package path component: {value:?}"));
    }
    Ok(())
}

pub fn store_name(qualified: &str) -> Option<String> {
    let parts: Vec<_> = qualified.split('/').collect();
    if parts.len() != 3 { return None; }
    let (base, version) = parts[2].split_once('@').unwrap_or((parts[2], ""));
    if parts[2].contains('@') && !version.split('.').all(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())) {
        return None;
    }
    if ![parts[0], parts[1], base].iter().all(|s| {
            s.as_bytes().first().is_some_and(u8::is_ascii_alphanumeric)
                && s.bytes()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-')
        })
    {
        return None;
    }
    let store = format!("formula.{}", parts.join("."));
    (store.len() <= 128).then_some(store)
}

pub fn qualified(store: &str) -> Option<String> {
    let name = store.strip_prefix("formula.")?.replacen('.', "/", 2);
    (store_name(&name).as_deref() == Some(store)).then_some(name)
}

pub fn managed_package_name(tool: &str) -> &str {
    match tool {
        "aws" => "awscli",
        "az" => "azure-cli",
        "cf" => "cloudflare-cli",
        "firebase" => "firebase-cli",
        "fly" => "flyctl",
        "gcloud" => "gcloud-cli",
        _ => tool,
    }
}

pub fn managed_display_version(version: &str) -> String {
    version.replace("-irnbru.", "+bru.")
}

pub fn require_normal_user() -> Result<()> {
    if unsafe {
        libc::getuid() == 0
            || libc::getuid() != libc::geteuid()
            || libc::getgid() != libc::getegid()
    } {
        return Err("run bru as your normal user, without sudo or setuid".into());
    }
    Ok(())
}

pub mod uv {
pub const MANAGER: &str = "/opt/bru/opt/uv/bin/uv";

pub const PREFIX: &str = "uv-python@";

pub fn version(s: &str) -> Option<(u8, u8)> {
    let (minor, patch) = s.strip_prefix("3.")?.split_once('.')?;
    let minor = minor.parse::<u8>().ok()?;
    let patch = patch.parse::<u8>().ok()?;
    (s == format!("3.{minor}.{patch}")).then_some((minor, patch))
}
}
pub fn managed_tool(name: &str) -> Option<&str> {
    Some(match name {
        "firebase-cli" | "firebase-tools" => "firebase",
        "vercel-cli" => "vercel",
        "azure-cli" => "az",
        "cloudflare-cli" | "cloudflare" => "cf",
        "flyctl" => "fly",
        "aws" | "awscli" | "awscli@2" => "aws",
        "gcloud-cli" | "google-cloud-sdk" => "gcloud",
        "gh" | "gcloud" | "az" | "doctl" | "vercel" | "firebase" | "hog" | "supabase" | "railway" | "keyring" => name,
        _ => return None,
    })
}
