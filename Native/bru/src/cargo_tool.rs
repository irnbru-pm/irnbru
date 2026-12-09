use crate::{Result, rustup};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const BINSTALL: &str = "/opt/bru/opt/cargo-binstall/bin/cargo-binstall";
pub const REGISTRY: &str = "https://crates.io/crates/";

#[derive(Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct Request {
    pub channel: String,
    pub name: String,
    pub version: Option<String>,
    pub binstall: bool,
    pub locked: bool,
    pub signed: bool,
}

pub fn crate_name(name: &str) -> bool {
    name != "cargo-binstall"
        && name.len() <= 64
        && name.as_bytes().first().is_some_and(u8::is_ascii_lowercase)
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"-_".contains(&b))
}

pub fn version(value: &str) -> bool {
    let release = value.split(['-', '+']).next().unwrap_or_default();
    value.len() <= 128
        && release.split('.').count() == 3
        && release
            .split('.')
            .all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-+".contains(&b))
        && crate::catalog::component(value).is_ok()
}

impl Request {
    pub fn validate(&self) -> Result<()> {
        if !crate_name(&self.name)
            || self.version.as_deref().is_some_and(|v| !version(v))
            || rustup::channel(&self.channel)? != self.channel
            || (self.binstall && self.locked)
            || (!self.binstall && self.signed)
        {
            return Err("unsupported protected Cargo tool request".into());
        }
        Ok(())
    }

    pub fn store_name(&self) -> String {
        format!("cargo.{}", self.name)
    }

    pub fn toolchain(&self) -> Result<PathBuf> {
        self.validate()?;
        if !Path::new(rustup::MANAGER).is_file() {
            return Err("Bru’s rustup must be installed.".into());
        }
        let root = rustup::root(&self.channel).canonicalize()?;
        if root.parent()
            != Some(&Path::new("/opt/bru/pkg").join(format!("rustup.{}", self.channel)))
            || !root
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| {
                    name.len() == 64
                        && name
                            .bytes()
                            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                })
        {
            return Err("unexpected Bru Rust toolchain location".into());
        }
        Ok(root)
    }

    pub fn binstall_binary(&self) -> Result<PathBuf> {
        let program = Path::new(BINSTALL)
            .canonicalize()
            .map_err(|_| "Install cargo-binstall separately with bru install cargo-binstall.")?;
        let parts = program.strip_prefix("/opt/bru/pkg/cargo-binstall")?;
        let version = parts
            .iter()
            .next()
            .and_then(|part| part.to_str())
            .ok_or("invalid cargo-binstall location")?;
        crate::catalog::component(version)?;
        if parts != Path::new(version).join("bin/cargo-binstall") {
            return Err("invalid cargo-binstall location".into());
        }
        Ok(program)
    }
}
