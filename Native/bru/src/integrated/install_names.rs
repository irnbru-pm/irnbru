//! Use the same local catalog as the install picker. The helper still reviews
//! the canonical package and resolves its release independently.
use crate::{Result, policy};
use serde::Deserialize;
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::Read,
    path::Path,
};

#[derive(Deserialize)]
struct Package {
    name: String,
    #[serde(default)]
    aliases: Vec<String>,
}

const BUNDLED: &[u8] =
    include_bytes!("../../../../Sources/IrnBruApp/Resources/PackageCatalog.json");

fn cached(path: &Path) -> Option<Vec<Package>> {
    let file = fs::File::open(path).ok()?;
    let limit = 8 * 1024 * 1024;
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() || metadata.len() > limit {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > limit {
        return None;
    }
    let packages: Vec<Package> = serde_json::from_slice(&bytes).ok()?;
    // Catalogs written before alias support contain names only.
    packages
        .iter()
        .any(|p| !p.aliases.is_empty())
        .then_some(packages)
}

pub(super) fn resolve(names: &[String]) -> Result<Vec<String>> {
    for name in names {
        policy::core_name(name)?;
    }
    let cache = std::env::home_dir().and_then(|home| {
        cached(&home.join("Library/Caches/dev.mxcl.irnbru/PackageCatalog-v2.json"))
    });
    let packages = match cache {
        Some(packages) => packages,
        None => serde_json::from_slice(BUNDLED)?,
    };
    resolve_using(names, &packages)
}

fn resolve_using(names: &[String], packages: &[Package]) -> Result<Vec<String>> {
    let exact: HashSet<_> = packages.iter().map(|p| p.name.as_str()).collect();
    let mut aliases = HashMap::new();
    for package in packages {
        for alias in &package.aliases {
            aliases.insert(alias.as_str(), package.name.as_str());
        }
    }
    let mut seen = HashSet::new();
    let mut resolved = Vec::new();
    for requested in names {
        let name = requested.as_str();
        let canonical = if let Some(tool) = super::managed_tool(name) {
            super::managed_package_name(tool)
        } else if name == "bru" || name == "jq" || exact.contains(name) {
            name
        } else {
            aliases.get(name).copied().unwrap_or(name)
        };
        policy::core_name(canonical)?;
        if seen.insert(canonical) {
            resolved.push(canonical.to_owned());
        }
    }
    Ok(resolved)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_homebrew_names_distinct_from_managed_cli_commands() {
        for name in ["cf", "fly", "vc"] {
            assert_eq!(super::super::managed_tool(name), None, "{name}");
        }
        for (name, tool, canonical) in [
            ("azure-cli", "az", "azure-cli"),
            ("cloudflare-cli", "cf", "cloudflare-cli"),
            ("firebase-tools", "firebase", "firebase-cli"),
            ("flyctl", "fly", "flyctl"),
            ("google-cloud-sdk", "gcloud", "gcloud-cli"),
            ("awscli@2", "aws", "awscli"),
        ] {
            assert_eq!(super::super::managed_tool(name), Some(tool));
            assert_eq!(super::super::managed_package_name(tool), canonical);
        }
    }

    #[test]
    fn resolves_only_exact_aliases_and_deduplicates_in_request_order() {
        let packages: Vec<Package> = serde_json::from_str(r#"[
            {"name":"python@9.1","aliases":["python","python3","existing","cloudflare-cli","vc"],"executables":["pip"]},
            {"name":"existing"},
            {"name":"vc"}
        ]"#).unwrap();
        let names = [
            "pip",
            "python",
            "vc",
            "existing",
            "python3",
            "python@9.1",
            "cloudflare-cli",
            "py",
        ]
        .map(String::from);
        assert_eq!(
            resolve_using(&names, &packages).unwrap(),
            ["pip", "python@9.1", "vc", "existing", "cloudflare-cli", "py"]
        );
    }
}
