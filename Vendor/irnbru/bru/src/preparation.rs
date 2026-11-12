//! Unprivileged full-tree preparation. Output is evidence, never publication authority.
use crate::{
    catalog::{Catalog, PackageSource},
    manager::Result,
    policy,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::Read,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::Path,
    sync::Arc,
};

pub const RECIPE: &str = "full-bottle-v2";
mod hooks;
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Dependency {
    pub name: String,
    pub generation: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Identity {
    pub recipe: String,
    pub name: String,
    pub version: String,
    pub bottle_url: String,
    pub bottle_digest: String,
    pub bottle_tag: String,
    pub metadata_digest: String,
    pub dependencies: Vec<Dependency>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preparation_digest: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub preparation_notices: Vec<String>,
}
#[derive(Debug, Serialize, Deserialize)]
pub struct Entry {
    pub path: String,
    pub kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub digest: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub executable: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target: Option<String>,
}
#[derive(Debug, Serialize, Deserialize)]
pub struct Manifest {
    pub format: u32,
    pub identity: String,
    pub entries: Vec<Entry>,
}
pub fn hash(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub async fn prepare(names: &[String], output: &Path) -> Result<()> {
    if unsafe { libc::geteuid() == 0 || libc::geteuid() != libc::getuid() } {
        return Err("preparation requires an unprivileged identity".into());
    }
    let packages = Catalog::new()?.resolve_for_preparation(names).await?;
    // Reject the entire closure before downloading or preparing anything.
    for package in &packages {
        if package.source != PackageSource::Homebrew {
            return Err(
                "Isotopes use their reviewed source; bottle preparation cannot replace gh".into(),
            );
        }
        hooks::validate(&package.formula.name, &package.metadata)?;
    }
    fs::create_dir(output)?;
    fs::set_permissions(output, fs::Permissions::from_mode(0o700))?;
    let output = output.canonicalize()?;
    // System trust is a preparation input: seal its resulting bytes into the
    // CA generation identity before assigning dependent generations.
    let mut ca_source = None;
    let mut ca_digest = None;
    if let Some(package) = packages
        .iter()
        .find(|p| p.formula.name == "ca-certificates")
    {
        let bottle = policy::core_bottle(&package.formula)?;
        let extracted = zb_io::network::download::StreamingDownloader::default()
            .with_bottle_limits()
            .extract(
                &bottle.url,
                &bottle.sha256,
                "ca-certificates",
                Arc::new(|_| {}),
                &output,
            )
            .await?;
        let source = extracted
            .path()
            .join("ca-certificates")
            .join(package.formula.effective_version());
        if source.canonicalize()? != source {
            return Err("redirected CA source".into());
        }
        let _ = manifest(&source, "{}")?;
        let staged = output.join("ca-source");
        fs::rename(source, &staged)?;
        ca_digest = Some(hooks::prepare_ca(&staged, &output)?);
        ca_source = Some(staged);
    }
    let mut identities = BTreeMap::new();
    let mut serialized = BTreeMap::new();
    let mut generations: BTreeMap<String, String> = BTreeMap::new();
    for package in &packages {
        let bottle = policy::core_bottle(&package.formula)?;
        let dependencies = package
            .formula
            .runtime_dependencies()
            .into_iter()
            .map(|name| {
                Ok(Dependency {
                    generation: generations
                        .get(&name)
                        .ok_or("dependency order is incomplete")?
                        .clone(),
                    name,
                })
            })
            .collect::<Result<Vec<_>>>()?;
        let identity = Identity {
            recipe: if ["node", "openssl@4"].contains(&package.formula.name.as_str()) {
                "full-bottle-v4"
            } else if package.formula.post_install_steps.is_empty()
                && package.formula.name != "uvwasi"
            {
                RECIPE
            } else if ["ca-certificates", "uvwasi"].contains(&package.formula.name.as_str()) {
                "full-bottle-v3"
            } else {
                "full-bottle-v5"
            }
            .into(),
            name: package.formula.name.clone(),
            version: package.formula.effective_version(),
            bottle_url: bottle.url,
            bottle_digest: bottle.sha256,
            bottle_tag: bottle.tag,
            metadata_digest: hash(&serde_json::to_vec(&package.metadata)?),
            dependencies,
            preparation_notices: hooks::notices(&package.formula.name, &package.metadata)?,
            preparation_digest: if package.formula.name == "ca-certificates" {
                ca_digest.clone()
            } else {
                None
            },
        };
        let bytes = serde_json::to_string(&identity)?;
        if bytes.len() > 128 * 1024 {
            return Err("generation identity exceeds size limit".into());
        }
        generations.insert(identity.name.clone(), hash(bytes.as_bytes()));
        serialized.insert(identity.name.clone(), bytes);
        identities.insert(identity.name.clone(), identity);
    }
    let mut downloader =
        zb_io::network::download::StreamingDownloader::default().with_bottle_limits();
    downloader.set_cancellation(crate::cancel::requested);
    let mut prepared_bytes = 0u64;
    for package in packages {
        crate::cancel::check()?;
        let name = &package.formula.name;
        let identity = &identities[name];
        let generation = &generations[name];
        let bottle = policy::core_bottle(&package.formula)?;
        let destination = output.join("pkg").join(name).join(generation);
        fs::create_dir_all(destination.parent().unwrap())?;
        if name == "ca-certificates" {
            fs::rename(
                ca_source.take().ok_or("missing prepared CA source")?,
                &destination,
            )?;
        } else {
            let extracted = downloader
                .clone()
                .with_remaining_bottle_budget(4 * 1024 * 1024 * 1024 - prepared_bytes)
                .extract(&bottle.url, &bottle.sha256, name, Arc::new(|_| {}), &output)
                .await?;
            let source = extracted.path().join(name).join(&identity.version);
            if source.canonicalize()? != source || !source.is_dir() {
                return Err("unexpected extracted package root".into());
            }
            fs::rename(source, &destination)?;
        }
        // Reject special files/hard links before invoking relocation tools.
        let _ = manifest(&destination, &serialized[name])?;
        hooks::prepare_files(
            name,
            &identity.version,
            &destination,
            &package.formula.post_install_steps,
        )?;
        normalize_examples(&destination)?;
        let mut mappings = vec![
            (
                destination.join("etc").to_string_lossy().into_owned(),
                "/etc".into(),
            ),
            (
                destination.join("var").to_string_lossy().into_owned(),
                "/var".into(),
            ),
            (
                destination.to_string_lossy().into_owned(),
                format!("/opt/bru/pkg/{name}/{generation}"),
            ),
        ];
        let mut closure = BTreeSet::new();
        let mut pending = vec![name.clone()];
        while let Some(dependency) = pending.pop() {
            if closure.insert(dependency.clone()) {
                pending.extend(
                    identities[&dependency]
                        .dependencies
                        .iter()
                        .map(|d| d.name.clone()),
                );
            }
        }
        for dependency in &closure {
            let record = &identities[dependency];
            let target = format!("/opt/bru/pkg/{dependency}/{}", generations[dependency]);
            if dependency == "openssl@4" {
                // This fixed-size OpenSSL default cannot hold a generation path.
                // Disable the default; public launchers set the pinned module path.
                for prefix in [bottle.build_prefix(), "@@HOMEBREW_PREFIX@@"] {
                    mappings.push((
                        format!(
                            "{prefix}/Cellar/openssl@4/{}/lib/ossl-modules",
                            record.version
                        ),
                        "/dev/null/irnbru-modules".into(),
                    ));
                }
                mappings.push((
                    format!(
                        "@@HOMEBREW_CELLAR@@/openssl@4/{}/lib/ossl-modules",
                        record.version
                    ),
                    "/dev/null/irnbru-modules".into(),
                ));
            }
            for prefix in [bottle.build_prefix(), "/opt/bru", "@@HOMEBREW_PREFIX@@"] {
                mappings.push((format!("{prefix}/opt/{dependency}"), target.clone()));
                mappings.push((
                    format!("{prefix}/Cellar/{dependency}/{}", record.version),
                    target.clone(),
                ));
                mappings.push((
                    format!("{prefix}/pkg/{dependency}/{}", record.version),
                    target.clone(),
                ));
            }
            mappings.push((
                format!("@@HOMEBREW_CELLAR@@/{dependency}/{}", record.version),
                target,
            ));
        }
        zb_io::extraction::patch::macos::relocate_keg_pinned(
            &destination,
            name,
            generation,
            bottle.build_prefix(),
            mappings.clone(),
        )?;
        hooks::adapt(name, &destination, &output, &generations)?;
        // Long non-load-command strings cannot always be expanded. Do not publish
        // a generation that still points at a mutable opt link or an old keg.
        reject_unpinned_paths(&destination, &mappings, bottle.build_prefix())?;
        let prepared = manifest(&destination, &serialized[name])?;
        prepared_bytes += prepared
            .entries
            .iter()
            .map(|e| e.size.unwrap_or(0))
            .sum::<u64>();
        if prepared_bytes > 4 * 1024 * 1024 * 1024 {
            return Err("preparation job exceeds storage budget".into());
        }
        let manifest_bytes = serde_json::to_vec(&prepared)?;
        if manifest_bytes.len() > 8 * 1024 * 1024 {
            return Err("prepared manifest exceeds size limit".into());
        }
        fs::write(destination.with_extension("json"), manifest_bytes)?;
        println!("Prepared {name} {} ({generation})", identity.version);
    }
    fs::write(
        output.join("plan.json"),
        serde_json::to_vec(&serde_json::json!({
            "format": 1, "requested": names, "generations": generations
        }))?,
    )?;
    Ok(())
}

// Supplied defaults are keg-local examples, never writable runtime state.
fn normalize_examples(root: &Path) -> Result<()> {
    let bottle = root.join(".bottle");
    if let Ok(info) = fs::symlink_metadata(&bottle) {
        if !info.is_dir() {
            return Err("bottle metadata directory is redirected".into());
        }
    }
    for name in ["etc", "var"] {
        let destination = root.join(format!("{name}.example"));
        for source in [root.join(name), bottle.join(name)] {
            match fs::symlink_metadata(&source) {
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
                Err(error) => return Err(error.into()),
                Ok(info) if !info.is_dir() => {
                    return Err("supplied defaults must be directories".into());
                }
                Ok(_) => {}
            }
            if fs::symlink_metadata(&destination).is_ok() {
                return Err("conflicting supplied example directories".into());
            }
            fs::rename(source, &destination)?;
        }
    }
    Ok(())
}

fn safe_path(path: &str) -> bool {
    !path.is_empty()
        && path.len() <= 1024
        && !path.bytes().any(|b| b < 32 || b == 127)
        && path
            .split('/')
            .all(|s| !s.is_empty() && s != "." && s != ".." && s.len() <= 255)
        && path != ".irnbru-receipt.json"
}

pub fn manifest(root: &Path, identity: &str) -> Result<Manifest> {
    let mut entries = Vec::new();
    let mut total = 0u64;
    for entry in walkdir::WalkDir::new(root)
        .follow_links(false)
        .min_depth(1)
        .sort_by_file_name()
    {
        let entry = entry?;
        let path = entry
            .path()
            .strip_prefix(root)?
            .to_str()
            .ok_or("non-UTF8 package path")?
            .to_owned();
        if !safe_path(&path) || entries.len() >= 32000 {
            return Err("unsafe or oversized package tree".into());
        }
        let info = fs::symlink_metadata(entry.path())?;
        let mut item = Entry {
            path,
            kind: String::new(),
            digest: None,
            size: None,
            executable: None,
            target: None,
        };
        if info.is_symlink() {
            let target = fs::read_link(entry.path())?
                .to_str()
                .ok_or("non-UTF8 symlink")?
                .to_owned();
            if target.len() > 1024 || target.bytes().any(|b| b < 32 || b == 127) {
                return Err("unsafe package symlink".into());
            }
            item.kind = "symlink".into();
            item.target = Some(target);
        } else if info.is_dir() {
            item.kind = "directory".into();
        } else if info.is_file() && info.nlink() == 1 && info.len() <= 256 * 1024 * 1024 {
            total += info.len();
            if total > 2 * 1024 * 1024 * 1024 {
                return Err("package exceeds size limit".into());
            }
            let mut file = fs::File::open(entry.path())?;
            let mut hasher = Sha256::new();
            let mut bytes = [0u8; 65536];
            let mut copied = 0u64;
            loop {
                let count = file.read(&mut bytes)?;
                if count == 0 {
                    break;
                }
                copied += count as u64;
                if copied > info.len() {
                    return Err("package grew while hashing".into());
                }
                hasher.update(&bytes[..count]);
            }
            if copied != info.len() {
                return Err("package changed while hashing".into());
            }
            item.kind = "file".into();
            item.digest = Some(
                hasher
                    .finalize()
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect(),
            );
            item.size = Some(info.len());
            item.executable = Some(info.mode() & 0o111 != 0);
        } else {
            return Err("special, hard-linked or oversized package file".into());
        }
        entries.push(item);
    }
    entries.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(Manifest {
        format: 1,
        identity: identity.into(),
        entries,
    })
}

fn reject_unpinned_paths(
    root: &Path,
    mappings: &[(String, String)],
    build_prefix: &str,
) -> Result<()> {
    let forbidden: Vec<&str> = mappings
        .iter()
        .map(|(old, _)| old.as_str())
        .chain([
            "/opt/bru/opt",
            "/opt/bru/bin",
            "/opt/bru/sbin",
            "/opt/bru/lib",
            "/opt/bru/libexec",
            "/opt/bru/share",
            "/opt/bru/include",
            build_prefix,
            "@@HOMEBREW_PREFIX@@",
            "@@HOMEBREW_CELLAR@@",
        ])
        .collect();
    let patterns = regex::bytes::RegexSet::new(
        forbidden
            .iter()
            .map(|path| format!("{}(?:/|\\x00|$)", regex::escape(path))),
    )?;
    // This exact configure diagnostic is printed by jq --build-configuration;
    // its prefix/libdir values are build provenance, not runtime search paths.
    let build_configuration = regex::bytes::Regex::new(
        r"^--disable-debug --disable-dependency-tracking --prefix=/[^\x00\s]+ --libdir=/[^\x00\s]+ --disable-silent-rules --disable-maintainer-mode CC=clang$",
    )?;
    // Abseil's compiled gtest/gmock assertion source locations are diagnostics,
    // not headers loaded by the dylib at runtime.
    let assertion_source =
        regex::bytes::Regex::new(r"^/opt/bru/+include/(?:gtest|gmock)/[A-Za-z0-9_/-]+\.h$")?;
    for entry in walkdir::WalkDir::new(root).follow_links(false) {
        let entry = entry?;
        let bytes = if entry.file_type().is_file() {
            fs::read(entry.path())?
        } else if entry.file_type().is_symlink() {
            fs::read_link(entry.path())?
                .to_string_lossy()
                .as_bytes()
                .to_vec()
        } else {
            continue;
        };
        let macho = bytes.starts_with(&[0xcf, 0xfa, 0xed, 0xfe]);
        let bytes = if macho
            && root
                .parent()
                .and_then(Path::file_name)
                .is_some_and(|n| n == "node")
            && entry.file_name() == "libnode.147.dylib"
        {
            without_node_build_metadata(&bytes)?
        } else {
            bytes
        };
        let mut normalized = Vec::with_capacity(bytes.len());
        for string in bytes.split_inclusive(|byte| *byte == 0) {
            if macho
                && string.last() == Some(&0)
                && (build_configuration.is_match(&string[..string.len() - 1])
                    || (entry.file_name().to_string_lossy().starts_with("libabsl_")
                        && assertion_source.is_match(&string[..string.len() - 1])))
            {
                normalized.push(0);
                continue;
            }
            for &byte in string {
                if byte != b'/' || normalized.last() != Some(&b'/') {
                    normalized.push(byte);
                }
            }
        }
        if let Some(index) = patterns.matches(&normalized).iter().next() {
            return Err(format!(
                "{}: unresolved runtime path {}",
                entry.path().display(),
                forbidden[index]
            )
            .into());
        }
    }
    Ok(())
}

// Node 26's V8 snapshot serializes process.config build metadata as length-prefixed
// strings. Only these exact header/prefix strings may be omitted from the runtime
// path audit; load commands and ordinary C strings must still pass it.
fn without_node_build_metadata(bytes: &[u8]) -> Result<Vec<u8>> {
    let pattern = regex::bytes::Regex::new(
        r"(?:-L)?/opt/bru/(?:/+opt/[a-z0-9@_-]+/(?:include|lib)|pkg/+node/[0-9._]+)",
    )?;
    let mut result = bytes.to_vec();
    for found in pattern.find_iter(bytes) {
        let start = found.start();
        if start < 12 {
            continue;
        }
        let header = &bytes[start - 12..start];
        let length = u32::from_le_bytes(header[8..12].try_into().unwrap()) as usize;
        if header[0] == 1
            && header[2] == 0x4f
            && header[4..8] == [3, 0, 0, 0]
            && length == found.len()
        {
            result[found.range()].fill(0);
        }
    }
    let assertion = regex::bytes::Regex::new(r"^/opt/bru/+opt/nbytes/include/nbytes\.h:[0-9]+$")?;
    let mut offset = 0;
    for string in bytes.split_inclusive(|b| *b == 0) {
        let content = string.strip_suffix(&[0]).unwrap_or(string);
        if assertion.is_match(content) {
            result[offset..offset + content.len()].fill(0);
        } else if content.starts_with(b"{\n  \"variables\":") {
            let mut config: serde_json::Value = serde_json::from_slice(content)?;
            let prefix = config["variables"]
                .as_object_mut()
                .ok_or("invalid Node build configuration")?
                .remove("node_prefix");
            let includes = config["target_defaults"]
                .as_object_mut()
                .ok_or("invalid Node build configuration")?
                .remove("include_dirs");
            let libraries = config["target_defaults"]
                .as_object_mut()
                .unwrap()
                .remove("libraries");
            if prefix.is_none()
                || includes.is_none()
                || libraries.is_none()
                || serde_json::to_string(&config)?.contains("/opt/bru")
            {
                return Err("unreviewed path in Node build configuration".into());
            }
            for found in pattern.find_iter(content) {
                result[offset + found.start()..offset + found.end()].fill(0);
            }
        }
        offset += string.len();
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    #[test]
    fn node_metadata_exception_requires_the_snapshot_header() {
        let path = b"/opt/bru//////opt/abseil/include";
        assert_eq!(without_node_build_metadata(path).unwrap(), path);
        let mut bytes = vec![1, 0x18, 0x4f, 0x64, 3, 0, 0, 0];
        bytes.extend_from_slice(&(path.len() as u32).to_le_bytes());
        bytes.extend_from_slice(path);
        assert!(
            without_node_build_metadata(&bytes).unwrap()[12..]
                .iter()
                .all(|b| *b == 0)
        );
        bytes[8] += 1;
        assert_eq!(without_node_build_metadata(&bytes).unwrap(), bytes);
    }
    #[test]
    fn node_json_exception_rejects_unreviewed_fields() {
        let config = b"{\n  \"variables\": {\"node_prefix\": \"/opt/bru/pkg/node/26.13.0_2\"}, \"target_defaults\": {\"include_dirs\": [], \"libraries\": []}}\0";
        let audited = without_node_build_metadata(config).unwrap();
        assert!(!audited.windows(8).any(|s| s == b"/opt/bru"));
        let unreviewed = String::from_utf8(config.to_vec()).unwrap().replace(
            "\"node_prefix\":",
            "\"runtime\": \"/opt/bru/opt/evil\", \"node_prefix\":",
        );
        assert!(without_node_build_metadata(unreviewed.as_bytes()).is_err());
    }
    #[test]
    fn bottle_defaults_become_keg_local_examples() {
        let root = tempfile::tempdir().unwrap();
        fs::create_dir_all(root.path().join(".bottle/etc/tool")).unwrap();
        fs::create_dir_all(root.path().join(".bottle/var/run/tool")).unwrap();
        fs::write(root.path().join(".bottle/etc/tool/config"), "defaults").unwrap();
        normalize_examples(root.path()).unwrap();
        assert_eq!(
            fs::read_to_string(root.path().join("etc.example/tool/config")).unwrap(),
            "defaults"
        );
        assert!(root.path().join("var.example/run/tool").is_dir());
        assert!(!root.path().join(".bottle/etc").exists());
        assert!(!root.path().join("etc").exists());
    }
    #[test]
    fn examples_reject_conflicts_and_redirected_roots() {
        for conflicting in ["etc.example", ".bottle/etc"] {
            let root = tempfile::tempdir().unwrap();
            fs::create_dir_all(root.path().join("etc")).unwrap();
            fs::create_dir_all(root.path().join(conflicting)).unwrap();
            assert!(normalize_examples(root.path()).is_err());
        }
        let root = tempfile::tempdir().unwrap();
        std::os::unix::fs::symlink("/tmp", root.path().join(".bottle")).unwrap();
        assert!(normalize_examples(root.path()).is_err());
    }

    use super::*;
    #[test]
    fn diagnostic_build_configuration_is_not_a_runtime_path() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("binary");
        let diagnostic = b"--disable-debug --disable-dependency-tracking --prefix=/opt/homebrew/Cellar/jq/1.8.2 --libdir=/opt/homebrew/Cellar/jq/1.8.2/lib --disable-silent-rules --disable-maintainer-mode CC=clang\0";
        let mut bytes = vec![0xcf, 0xfa, 0xed, 0xfe, 0];
        bytes.extend_from_slice(diagnostic);
        fs::write(&path, &bytes).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_ok());
        bytes.extend_from_slice(b"/opt/homebrew/Cellar/jq/1.8.2/lib/libjq.dylib\0");
        fs::write(&path, bytes).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
        fs::write(&path, diagnostic).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
    }
    #[test]
    fn inventories_the_complete_tree_without_following_links() {
        let root = tempfile::tempdir().unwrap();
        fs::create_dir_all(root.path().join("share/man")).unwrap();
        fs::write(root.path().join("share/man/tool.1"), b"manual").unwrap();
        std::os::unix::fs::symlink("tool.1", root.path().join("share/man/alias.1")).unwrap();
        let result = manifest(root.path(), "{}").unwrap();
        assert_eq!(result.entries.len(), 4);
        assert_eq!(
            result
                .entries
                .iter()
                .find(|e| e.path.ends_with("alias.1"))
                .unwrap()
                .kind,
            "symlink"
        );
        fs::hard_link(
            root.path().join("share/man/tool.1"),
            root.path().join("linked"),
        )
        .unwrap();
        assert!(manifest(root.path(), "{}").is_err());
    }
    #[test]
    fn detects_padded_mutable_dependency_paths() {
        let root = tempfile::tempdir().unwrap();
        fs::write(
            root.path().join("binary"),
            b"header\0/opt/bru////opt/libx/x\0",
        )
        .unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
        fs::write(
            root.path().join("binary"),
            b"header\0/opt/bru/lib/libx.dylib\0",
        )
        .unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
    }
}

#[cfg(test)]
mod rejection_tests {
    use super::*;
    #[tokio::test]
    async fn isotope_is_rejected_before_creating_output() {
        let temp = tempfile::tempdir().unwrap();
        let output = temp.path().join("output");
        assert!(prepare(&["gh".into()], &output).await.is_err());
        assert!(!output.exists());
    }
}
