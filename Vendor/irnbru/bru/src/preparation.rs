//! Unprivileged full-tree preparation. Output is evidence, never publication authority.
use crate::{
    Result,
    catalog::{Catalog, PackageSource},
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
mod relocation;
pub(crate) mod script_exemptions;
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
    if crate::preparation_sandbox::active() {
        let selection = packages.iter().map(|package| {
            let bottle = policy::core_bottle(&package.formula)?;
            Ok(serde_json::json!({
                "name": package.formula.name, "version": package.formula.effective_version(),
                "bottle_url": bottle.url, "bottle_digest": bottle.sha256, "bottle_tag": bottle.tag,
                "metadata_digest": hash(&serde_json::to_vec(&package.metadata)?),
                "dependencies": package.formula.runtime_dependencies(),
                "notices": hooks::notices(&package.formula.name, &package.metadata)?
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
    fs::create_dir(output)?;
    fs::set_permissions(output, fs::Permissions::from_mode(0o700))?;
    let output = output.canonicalize()?;
    let mut identities = BTreeMap::new();
    let mut serialized = BTreeMap::new();
    let mut generations: BTreeMap<String, String> = BTreeMap::new();
    let mut prepared_bytes = 0u64;
    for package in &packages {
        crate::cancel::check()?;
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
            recipe: "full-bottle-v6".into(),
            name: package.formula.name.clone(),
            version: package.formula.effective_version(),
            bottle_url: bottle.url,
            bottle_digest: bottle.sha256,
            bottle_tag: bottle.tag,
            metadata_digest: hash(&serde_json::to_vec(&package.metadata)?),
            dependencies,
            preparation_notices: hooks::notices(&package.formula.name, &package.metadata)?,
            preparation_digest,
        };
        let bytes = serde_json::to_string(&identity)?;
        if bytes.len() > 128 * 1024 {
            return Err("generation identity exceeds size limit".into());
        }
        generations.insert(identity.name.clone(), hash(bytes.as_bytes()));
        serialized.insert(identity.name.clone(), bytes);
        println!("Staged {} {}", identity.name, identity.version);
        identities.insert(identity.name.clone(), identity);
    }
    let mut prepared_bytes = 0u64;
    for package in packages {
        crate::cancel::check()?;
        let name = &package.formula.name;
        let identity = &identities[name];
        let generation = &generations[name];
        let bottle = policy::core_bottle(&package.formula)?;
        let destination = output.join("pkg").join(name).join(generation);
        fs::create_dir_all(destination.parent().unwrap())?;
        fs::rename(output.join(format!("prepare-{name}")), &destination)?;
        let mut mappings = vec![
            (
                output
                    .join(format!("prepare-{name}"))
                    .to_string_lossy()
                    .into_owned(),
                format!("/opt/bru/pkg/{name}/{generation}"),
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
        progress(&output, &format!("Relocating and verifying {name}…"));
        let relocations = relocation::mappings(
            &destination,
            &output,
            &closure,
            &generations,
            bottle.build_prefix(),
            &mut mappings,
        )?;
        zb_io::extraction::patch::macos::relocate_keg_pinned(
            &destination,
            name,
            generation,
            bottle.build_prefix(),
            mappings.clone(),
        )?;
        // Long non-load-command strings cannot always be expanded. Do not publish
        // a generation that still points at a mutable opt link or an old keg.
        reject_unpinned_paths(&destination, &mappings, bottle.build_prefix())?;
        let mut prepared = manifest(&destination, &serialized[name])?;
        prepared.relocations = relocations;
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
        relocations: Vec::new(),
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
    // Autoconf build flags record provenance rather than runtime search paths.
    let build_configuration = regex::bytes::Regex::new(
        r"^--disable-debug --disable-dependency-tracking --prefix=/[^\x00\s]+ --libdir=/[^\x00\s]+ --disable-silent-rules --disable-maintainer-mode CC=clang$",
    )?;
    // Compiled gtest/gmock assertion source locations are diagnostic strings.
    let assertion_source =
        regex::bytes::Regex::new(r"^/opt/bru/+include/(?:gtest|gmock)/[A-Za-z0-9_/-]+\.h$")?;
    let executable_example =
        regex::bytes::Regex::new(r"(?m)^- `<executable-path>` e\.g\. `/[^\x00`\r\n]+`\r?\n")?;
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
                && (build_configuration.is_match(&string[..string.len() - 1])
                    || assertion_source.is_match(&string[..string.len() - 1]))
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
        // Markdown CLI help examples describe user-supplied paths, not dependency lookups.
        let normalized = if macho {
            executable_example.replace_all(&normalized, &b""[..])
        } else {
            std::borrow::Cow::Borrowed(normalized.as_slice())
        };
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
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_ok());
        bytes.extend_from_slice(b"/opt/homebrew/Cellar/jq/1.8.2/lib/libjq.dylib\0");
        fs::write(&path, bytes).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
        fs::write(&path, diagnostic).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
    }
    #[test]
    fn embedded_executable_help_example_is_not_a_runtime_dependency() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("binary");
        let example = b"Python selection:\n- `<executable-path>` e.g. `/opt/bru/bin/python3`\n- `<executable-name>` e.g. `mypython3`\n";
        let mut bytes = vec![0xcf, 0xfa, 0xed, 0xfe, 0];
        bytes.extend_from_slice(example);
        fs::write(&path, &bytes).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_ok());
        // Do not ignore the rest of a compiled string containing a help example.
        bytes.extend_from_slice(b"/opt/bru/bin/python3\0");
        fs::write(&path, bytes).unwrap();
        assert!(reject_unpinned_paths(root.path(), &[], "/opt/homebrew").is_err());
        fs::write(&path, example).unwrap();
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
