// The archive and the two signed executable digests in UV.swift are reviewed together.
pub const VERSION: &str = "0.13.16";
pub const TAG: &str = "astral-arm64";
pub const MANAGER: &str = "/opt/bru/opt/uv/bin/uv";

pub fn archive() -> zb_core::SelectedBottle {
    zb_core::SelectedBottle {
        tag: TAG.into(),
        url: format!(
            "https://github.com/astral-sh/uv/releases/download/{VERSION}/uv-aarch64-apple-darwin.tar.gz"
        ),
        sha256: "6705a3fdf9d789910aeb02bcd0b5aa865c62e7a524c5ef997599f263d98ec94c".into(),
        cellar: None,
    }
}

pub const PREFIX: &str = "uv-python@";

pub fn version(s: &str) -> Option<(u8, u8)> {
    let (minor, patch) = s.strip_prefix("3.")?.split_once('.')?;
    let minor = minor.parse::<u8>().ok()?;
    let patch = patch.parse::<u8>().ok()?;
    (s == format!("3.{minor}.{patch}")).then_some((minor, patch))
}
