//! Unprivileged full-tree preparation. Output is evidence, never publication authority.
use crate::{
    Result,
    catalog::{Catalog, PackageSource},
    policy,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    io::Read,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::Path,
    sync::Arc,
};

pub const RECIPE: &str = "full-bottle-v2";
mod hooks;
pub(crate) mod script_exemptions;
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Dependency {
    pub name: String,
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
    pub keg_only: bool,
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
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub relocations: Vec<String>,
}
pub fn hash(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn await_approval(mut input: impl std::io::Read) -> Result<()> {
    let mut approval = [0u8];
    input.read_exact(&mut approval)?;
    if approval != [1] { return Err("preparation was not approved".into()); }
    Ok(())
}

fn progress(output: &Path, message: &str) {
    // Best-effort display only; the privileged parent never trusts this for authorization.
    if !crate::preparation_sandbox::active() { return; }
    let temporary = output.with_file_name("progress.tmp");
    if let Ok(bytes) = serde_json::to_vec(message) {
        if fs::write(&temporary, bytes).is_ok() {
            let _ = fs::rename(temporary, output.with_file_name("progress.json"));
        }
    }
}

pub(crate) fn validate_package(package: &mut crate::catalog::Package) -> Result<()> {
    if package.source != PackageSource::Homebrew {
        return Err("Isotopes use their reviewed source; bottle preparation cannot replace gh".into());
    }
    package.formula.post_install_steps = hooks::validate(&package.formula.name, &package.metadata)?;
    hooks::notices(&package.formula.post_install_steps)?;
    Ok(())
}

pub async fn prepare(names: &[String], output: &Path) -> Result<()> {
    if unsafe { libc::geteuid() == 0 || libc::geteuid() != libc::getuid() } {
        return Err("preparation requires an unprivileged identity".into());
    }
    let mut packages = Catalog::new()?.resolve(names).await?;
    // Reject the entire closure before downloading or preparing anything.
    for package in &mut packages {
        validate_package(package)?;
    }
    if crate::preparation_sandbox::active() {
        let selection = packages.iter().map(|package| {
            let bottle = policy::core_bottle(&package.formula)?;
            Ok(serde_json::json!({
                "name": package.formula.name, "version": package.formula.effective_version(),
                "bottle_url": bottle.url, "bottle_digest": bottle.sha256, "bottle_tag": bottle.tag,
                "metadata_digest": hash(&serde_json::to_vec(&package.metadata)?),
                "dependencies": package.formula.runtime_dependencies(),
                "keg_only": package.formula.is_keg_only(),
                "notices": hooks::notices(&package.formula.post_install_steps)?
            }))
        }).collect::<Result<Vec<_>>>()?;
        let bytes = serde_json::to_vec(&selection)?;
        if bytes.len() > 1024 * 1024 { return Err("resolved plan exceeds size limit".into()); }
        let temporary = output.with_file_name("resolved.tmp");
        fs::write(&temporary, bytes)?;
        fs::rename(temporary, output.with_file_name("resolved.json"))?;
        // Only the privileged parent holds the other end; no worker-writable approval file.
        await_approval(std::io::stdin())?;
    }
    let mut current = None;
    prepare_packages(names, output, &packages, &mut current).await.map_err(|error| {
        let Some(failed) = current else { return error };
        // Catalog resolution orders dependencies before their dependants.
        let mut affected = std::collections::BTreeSet::from([failed]);
        for package in &packages {
            if package.formula.runtime_dependencies().iter().any(|dep| affected.contains(dep.as_str())) {
                affected.insert(&package.formula.name);
            }
        }
        let roots: Vec<_> = names.iter().map(String::as_str).filter(|name| affected.contains(name)).collect();
        format!("Affected packages: {}\n{failed}: {error}", roots.join(", ")).into()
    })
}

async fn prepare_packages<'a>(names: &[String], output: &Path, packages: &'a [crate::catalog::Package],
                              current: &mut Option<&'a str>) -> Result<()> {
    fs::create_dir(output)?;
    fs::set_permissions(output, fs::Permissions::from_mode(0o700))?;
    let output = output.canonicalize()?;
    let mut identities = BTreeMap::new();
    let mut serialized = BTreeMap::new();
    let mut prepared_bytes = 0u64;
    for package in packages {
        *current = Some(&package.formula.name);
        crate::cancel::check()?;
        let bottle = policy::core_bottle(&package.formula)?;
        let dependencies = package
            .formula
            .runtime_dependencies()
            .into_iter()
            .map(|name| {
                if !identities.contains_key(&name) {
                    return Err("dependency order is incomplete".into());
                }
                Ok(Dependency { name })
            })
            .collect::<Result<Vec<_>>>()?;
        progress(&output, &format!("Downloading and verifying {}…", package.formula.name));
        let extracted = zb_io::network::download::StreamingDownloader::default()
            .with_bottle_limits()
            .with_remaining_bottle_budget(4 * 1024 * 1024 * 1024 - prepared_bytes)
            .extract(
                &bottle.url,
                &bottle.sha256,
                &package.formula.name,
                Arc::new(|_| {}),
                &output,
            )
            .await?;
        let source = extracted
            .path()
            .join(&package.formula.name)
            .join(package.formula.effective_version());
        if source.canonicalize()? != source || !source.is_dir() {
            return Err("unexpected extracted package root".into());
        }
        progress(&output, &format!("Preparing {}…", package.formula.name));
        let staged = output.join(format!("prepare-{}", package.formula.name));
        fs::rename(source, &staged)?;
        let _ = manifest(&staged, "{}")?;
        stage_defaults(&staged)?;
        hooks::dependency_inputs(
            &package.formula.name,
            &package.formula.effective_version(),
            &staged,
            &package.formula.post_install_steps,
            &dependencies
                .iter()
                .map(|d| output.join(format!("prepare-{}", d.name)))
                .collect::<Vec<_>>(),
        )?;
        hooks::prepare_files(
            &package.formula.name,
            &package.formula.effective_version(),
            &staged,
            &package.formula.post_install_steps,
        )?;
        normalize_examples(&staged)?;
        if package.formula.name == "ca-certificates" {
            hooks::order_ca_bundle(&staged, &package.formula.effective_version())?;
        }
        let prepared = manifest(&staged, "{}")?;
        prepared_bytes += prepared
            .entries
            .iter()
            .map(|e| e.size.unwrap_or(0))
            .sum::<u64>();
        if prepared_bytes > 4 * 1024 * 1024 * 1024 {
            return Err("preparation job exceeds storage budget".into());
        }
        let preparation_digest = Some(hooks::digest(&staged)?);
        let identity = Identity {
            recipe: "full-bottle-v7".into(),
            name: package.formula.name.clone(),
            version: package.formula.effective_version(),
            bottle_url: bottle.url,
            bottle_digest: bottle.sha256,
            bottle_tag: bottle.tag,
            metadata_digest: hash(&serde_json::to_vec(&package.metadata)?),
            dependencies,
            preparation_notices: hooks::notices(&package.formula.post_install_steps)?,
            preparation_digest,
            keg_only: package.formula.is_keg_only(),
        };
        let bytes = serde_json::to_string(&identity)?;
        if bytes.len() > 128 * 1024 {
            return Err("generation identity exceeds size limit".into());
        }
        serialized.insert(identity.name.clone(), bytes);
        if !crate::preparation_sandbox::active() { println!("Staged {} {}", identity.name, identity.version); }
        identities.insert(identity.name.clone(), identity);
    }
    let mut prepared_bytes = 0u64;
    for package in packages {
        *current = Some(&package.formula.name);
        crate::cancel::check()?;
        let name = &package.formula.name;
        let identity = &identities[name];
        let version = &identity.version;
        let bottle = policy::core_bottle(&package.formula)?;
        let destination = output.join("pkg").join(name).join(version);
        fs::create_dir_all(destination.parent().unwrap())?;
        fs::rename(output.join(format!("prepare-{name}")), &destination)?;
        let mappings = vec![
            (
                output
                    .join(format!("prepare-{name}"))
                    .to_string_lossy()
                    .into_owned(),
                format!("/opt/bru/pkg/{name}/{version}"),
            ),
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
                format!("/opt/bru/pkg/{name}/{version}"),
            ),
        ];
        progress(&output, &format!("Relocating and verifying {name}…"));
        zb_io::extraction::patch::macos::relocate_prepared_keg(
            &destination,
            name,
            version,
            bottle.build_prefix(),
            mappings.clone(),
        )?;
        reject_build_paths(&destination, &mappings, bottle.build_prefix())?;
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
        fs::write(destination.with_file_name(format!("{version}.json")), manifest_bytes)?;
        if !crate::preparation_sandbox::active() { println!("Prepared {name} {} ({version})", identity.version); }
    }
    *current = None;
    fs::write(
        output.join("plan.json"),
        serde_json::to_vec(&serde_json::json!({
            "format": 1, "requested": names, "generations": identities.iter().map(|(name, identity)| (name, &identity.version)).collect::<BTreeMap<_, _>>()
        }))?,
    )?;
    Ok(())
}

// Supplied defaults are keg-local examples, never writable runtime state.
fn stage_defaults(root: &Path) -> Result<()> {
    fn merge(source: &Path, target: &Path) -> Result<()> {
        if !fs::symlink_metadata(source)?.is_dir() {
            return Err("redirected supplied defaults".into());
        }
        match fs::symlink_metadata(target) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                fs::rename(source, target)?;
                return Ok(());
            }
            Ok(m) if m.is_dir() => {}
            _ => return Err("conflicting supplied defaults".into()),
        }
        for entry in fs::read_dir(source)? {
            let entry = entry?;
            let dest = target.join(entry.file_name());
            if entry.file_type()?.is_dir() {
                merge(&entry.path(), &dest)?;
            } else {
                if fs::symlink_metadata(&dest).is_ok() {
                    return Err("conflicting supplied default file".into());
                }
                fs::rename(entry.path(), dest)?;
            }
        }
        fs::remove_dir(source)?;
        Ok(())
    }
    let bottle = root.join(".bottle");
    if fs::symlink_metadata(&bottle).is_ok_and(|m| !m.is_dir()) {
        return Err("redirected bottle defaults".into());
    }
    for name in ["etc", "var"] {
        let source = bottle.join(name);
        if fs::symlink_metadata(&source).is_ok() {
            merge(&source, &root.join(name))?;
        }
    }
    Ok(())
}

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
        } else if info.is_file() && info.nlink() == 1 && info.len() <= zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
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
        relocations: Vec::new(),
    })
}

fn reject_build_paths(
    root: &Path,
    mappings: &[(String, String)],
    build_prefix: &str,
) -> Result<()> {
    let forbidden: Vec<&str> = mappings
        .iter()
        .map(|(old, _)| old.as_str())
        .chain([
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
    // Autoconf build flags record provenance rather than runtime search paths.
    let build_configuration = regex::bytes::Regex::new(
        r"^--disable-debug --disable-dependency-tracking --prefix=/[^\x00\s]+ --libdir=/[^\x00\s]+ --disable-silent-rules --disable-maintainer-mode CC=clang$",
    )?;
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
        let mut normalized = Vec::with_capacity(bytes.len());
        for string in bytes.split_inclusive(|byte| *byte == 0) {
            if macho
                && string.last() == Some(&0)
                && build_configuration.is_match(&string[..string.len() - 1])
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

#[cfg(test)]
mod tests {
    #[test]
    fn preparation_requires_parent_approval_byte() {
        assert!(super::await_approval(&b""[..]).is_err());
        assert!(super::await_approval(&b"0"[..]).is_err());
        assert!(super::await_approval(&[1u8][..]).is_ok());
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
        bytes.extend_from_slice(b"/opt/bru/include/gtest/internal/gtest-port.h\0");
        fs::write(&path, &bytes).unwrap();
        assert!(reject_build_paths(root.path(), &[], "/opt/homebrew").is_ok());
        bytes.extend_from_slice(b"/opt/homebrew/Cellar/jq/1.8.2/lib/libjq.dylib\0");
        fs::write(&path, bytes).unwrap();
        assert!(reject_build_paths(root.path(), &[], "/opt/homebrew").is_err());
        fs::write(&path, diagnostic).unwrap();
        assert!(reject_build_paths(root.path(), &[], "/opt/homebrew").is_err());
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
    fn accepts_public_paths_but_rejects_unrelocated_build_paths() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("binary");
        fs::write(&path, b"header\0/opt/bru////opt/libx/x\0/opt/bru/bin/herdr\0").unwrap();
        assert!(reject_build_paths(root.path(), &[], "/opt/homebrew").is_ok());
        for old in ["/opt/homebrew////bin/herdr", "@@HOMEBREW_PREFIX@@/bin/herdr", "/private/stage/bin/herdr"] {
            fs::write(&path, old).unwrap();
            assert!(reject_build_paths(root.path(), &[("/private/stage".into(), "/opt/bru/pkg/herdr/0.9.5".into())], "/opt/homebrew").is_err());
        }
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
