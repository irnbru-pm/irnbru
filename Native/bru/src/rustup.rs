//! Official native toolchains. Only the preparation worker runs rustup mutations.
use crate::Result;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
};
pub const MANAGER: &str = "/opt/bru/opt/rustup/libexec/bin/rustup";
pub const PROXIES: &[&str] = &[
    "rustup",
    "cargo",
    "rustc",
    "rustdoc",
    "rustfmt",
    "cargo-fmt",
    "clippy-driver",
    "cargo-clippy",
    "rust-analyzer",
    "cargo-miri",
    "rust-lldb",
    "rust-gdb",
    "rust-gdbgui",
    "rls",
];
pub const RECORD: &str = "lib/rustlib/irnbru-toolchain.json";
pub fn host() -> &'static str {
    if cfg!(target_arch = "aarch64") {
        "aarch64-apple-darwin"
    } else {
        "x86_64-apple-darwin"
    }
}
pub fn channel(value: &str) -> Result<String> {
    let value = value.strip_suffix(&format!("-{}", host())).unwrap_or(value);
    let pattern = regex::Regex::new(
        r"^(stable|beta|nightly|[0-9]+\.[0-9]+(\.[0-9]+)?)(-[0-9]{4}-[0-9]{2}-[0-9]{2})?$",
    )?;
    if value.len() > 80 || !pattern.is_match(value) {
        return Err(format!("unsupported Rust toolchain: {value}").into());
    }
    Ok(value.into())
}
pub fn root(channel: &str) -> PathBuf {
    Path::new("/opt/bru/opt").join(format!("rustup.{channel}"))
}
#[derive(Debug, Deserialize, Serialize)]
pub struct Request {
    pub channel: String,
    pub action: String,
    pub profile: Option<String>,
    pub components: BTreeSet<String>,
    pub targets: BTreeSet<String>,
}
#[derive(Debug, Deserialize, Serialize)]
pub struct Record {
    pub profile: String,
    pub date: String,
    pub version: String,
    pub components: BTreeSet<String>,
    pub targets: BTreeSet<String>,
}
impl Record {
    pub fn read(tree: &Path) -> Result<Self> {
        Ok(serde_json::from_reader(fs::File::open(tree.join(RECORD))?)?)
    }
}
