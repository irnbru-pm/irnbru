use super::{Package, PackageSource};
use serde_json::json;

#[derive(Clone, Debug, serde::Deserialize)]
pub(super) struct Release {
    pub version: String,
    archive: String,
}

impl Release {
    pub(super) fn package(&self, name: &str) -> Result<Package, String> {
        let parts: Vec<_> = self.version.split('.').collect();
        if parts.len() != 3 || parts.iter().any(|s| s.parse::<u32>().map(|n| n.to_string()).as_deref() != Ok(*s))
            || self.archive.len() != 64 || !self.archive.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()) {
            return Err(format!("Invalid reviewed {name} release"));
        }
        let (desc, license) = match name {
            "mise" => ("Signed mise development tool manager", "MIT"),
            "uv" => ("Signed Astral Python package manager", "MIT OR Apache-2.0"),
            _ => return Err("Unknown vendor package".into()),
        };
        let metadata = json!({
            "name": name, "versions": {"stable": self.version}, "dependencies": [],
            "desc": desc, "license": license, "vendor_archive": self.archive,
            "bottle": {"stable": {"files": {}}}
        });
        Ok(Package {
            formula: serde_json::from_value(metadata.clone()).map_err(|e| e.to_string())?,
            metadata,
            reviewed_core_pin: false,
            source: PackageSource::Homebrew,
        })
    }
}

pub(super) fn archive(package: &Package) -> Result<zb_core::SelectedBottle, String> {
    let version = package.formula.effective_version();
    let (tag, url) = match package.formula.name.as_str() {
        "mise" => (crate::mise::TAG, format!("https://github.com/jdx/mise/releases/download/v{version}/mise-v{version}-macos-arm64.tar.gz")),
        "uv" => (crate::uv::TAG, format!("https://github.com/astral-sh/uv/releases/download/{version}/uv-aarch64-apple-darwin.tar.gz")),
        _ => return Err("Unknown vendor archive".into()),
    };
    Ok(zb_core::SelectedBottle {
        tag: tag.into(), url,
        sha256: package.metadata["vendor_archive"].as_str().ok_or("Missing signed vendor digest")?.into(),
        cellar: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;

    #[tokio::test]
    async fn install_and_upgrade_follow_signed_releases_without_homebrew() {
        let catalog = Catalog::for_update_test("http://127.0.0.1:1".into());
        for name in ["mise", "uv"] {
            let packages = catalog.resolve(&[name.into()]).await.unwrap();
            assert_eq!(packages.len(), 1);
            let update = catalog.fetch_for_update(name).await.unwrap();
            let archive = update.archive().unwrap();
            assert_eq!(packages[0].archive().unwrap(), archive);
            assert!(archive.url.contains(&update.formula.effective_version()));
            let mut release = Release { version: "2099.1.2".into(), archive: "a".repeat(64) };
            assert!(release.package(name).unwrap().archive().unwrap().url.contains("2099.1.2"));
            release.version = "../evil".into();
            assert!(release.package(name).is_err());
        }
    }
}
