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
    #[serde(default)]
    pub fallback: bool,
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
        && crate::component(value).is_ok()
}

fn toolchain_directory(name: &str) -> bool {
    // Older toolchains used the generation digest as the directory name.
    if name.len() == 64
        && name
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return true;
    }
    match name.split_once('_') {
        None => version(name),
        Some((release, suffix)) => {
            version(release)
                && suffix.parse::<u32>().is_ok_and(|revision| {
                    (2..=10_000).contains(&revision) && revision.to_string() == suffix
                })
        }
    }
}

impl Request {
    pub fn validate(&self) -> Result<()> {
        if !crate_name(&self.name)
            || self.version.as_deref().is_some_and(|v| !version(v))
            || rustup::channel(&self.channel)? != self.channel
            || (self.fallback && (!self.binstall || self.signed))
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
        self.validate_toolchain_root(&root)?;
        Ok(root)
    }

    fn validate_toolchain_root(&self, root: &Path) -> Result<()> {
        if root.parent()
            != Some(&Path::new("/opt/bru/pkg").join(format!("rustup.{}", self.channel)))
            || !root
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(toolchain_directory)
        {
            return Err("unexpected Bru Rust toolchain location".into());
        }
        Ok(())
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
        crate::component(version)?;
        if parts != Path::new(version).join("bin/cargo-binstall") {
            return Err("invalid cargo-binstall location".into());
        }
        Ok(program)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binstall_toolchain_location() -> Result<()> {
        let request = Request {
            channel: "1.100".into(),
            name: "hyperfine".into(),
            version: None,
            binstall: true,
            fallback: false,
            locked: false,
            signed: false,
        };
        let rack = Path::new("/opt/bru/pkg/rustup.1.100");
        for name in ["1.100.1", "1.100.1_2", &"a".repeat(64)] {
            request.validate_toolchain_root(&rack.join(name))?;
        }
        for name in [
            "1.100.1_1",
            "1.100.1_02",
            "1.100.1_bad",
            "1.100.1/bin",
            "other",
        ] {
            assert!(request.validate_toolchain_root(&rack.join(name)).is_err());
        }
        assert!(
            request
                .validate_toolchain_root(Path::new("/opt/bru/pkg/rustup.stable/1.100.1"))
                .is_err()
        );
        Ok(())
    }
}
