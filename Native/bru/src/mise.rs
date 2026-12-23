use crate::catalog::{Package, PackageSource};
use std::{fs, path::Path};

// Review the archive and the extracted file pins in Mise.swift together.
pub const VERSION: &str = "2026.12.15";
pub const TAG: &str = "jdx-arm64";
pub const NOTICE: &str = "Install signed mise from jdx/mise. Tools installed through mise are outside IrnBru approval.";

pub fn package() -> Result<Package, String> {
    let metadata = serde_json::json!({
        "name":"mise", "versions":{"stable":VERSION}, "dependencies":[],
        "desc":"Signed mise development tool manager", "license":"MIT",
        "bottle":{"stable":{"files":{}}}
    });
    Ok(Package {
        formula: serde_json::from_value(metadata.clone()).map_err(|e| e.to_string())?,
        metadata,
        reviewed_core_pin: false,
        source: PackageSource::Homebrew,
    })
}

pub fn archive() -> zb_core::SelectedBottle {
    zb_core::SelectedBottle {
        tag: TAG.into(),
        url: format!("https://github.com/jdx/mise/releases/download/v{VERSION}/mise-v{VERSION}-macos-arm64.tar.gz"),
        sha256: "faabf95980a7394b976e059c09f95d33cc25ea2f7f896950e3d80103bc8520e4".into(),
        cellar: None,
    }
}

pub fn stage(root: &Path, staged: &Path) -> std::io::Result<()> {
    // Exclude the build dependency file and Fish auto-activation hook.
    for (source, destination) in [
        ("bin/mise", "bin/mise"),
        ("LICENSE", "LICENSE"),
        ("man/man1/mise.1", "share/man/man1/mise.1"),
    ] {
        let path = staged.join(destination);
        fs::create_dir_all(path.parent().unwrap())?;
        fs::rename(root.join("mise").join(source), path)?;
    }
    fs::create_dir_all(staged.join("lib/mise"))?;
    fs::write(staged.join("lib/mise/mise-self-update-instructions.toml"),
        "message = \"Run bru upgrade mise\"\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;

    #[tokio::test]
    async fn install_and_upgrade_resolve_the_same_release_without_homebrew() {
        let catalog = Catalog::for_update_test("http://127.0.0.1:1".into());
        let packages = catalog.resolve(&["mise".into()]).await.unwrap();
        assert_eq!(packages.len(), 1);
        let update = catalog.fetch_for_update("mise").await.unwrap();
        for package in [&packages[0], &update] {
            assert_eq!(package.formula.effective_version(), VERSION);
            assert_eq!(package.archive().unwrap(), archive());
        }
    }
}
