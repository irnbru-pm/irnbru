//! Unprivileged full-tree preparation. Output is evidence, never publication authority.
use crate::{
    Result,
    catalog::{Catalog, PackageSource},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zb_io::network::download::StreamingDownloader;
use std::{
    collections::BTreeMap,
    fs,
    io::Read,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::Path,
    sync::Arc,
};

pub const RECIPE: &str = "full-bottle-v2";
mod data_stores;
mod documentation;
mod manual_services;
mod reviewed_hooks;
mod hooks;
mod qt;
mod legacy_python;
mod llvm;
mod php;
mod service;
mod npm;
mod cargo;
pub use cargo::{cargo_shim, compile_job as compile_cargo_job, prepare_job as prepare_cargo_job, start_compiler as start_cargo_compiler};
mod go;
mod uv;
mod rustup;
pub(crate) mod script_exemptions;
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Dependency {
    pub name: String,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TapMetadata {
    pub desc: Option<String>,
    pub homepage: Option<String>,
}

fn tap_metadata(package: &crate::catalog::Package) -> Option<TapMetadata> {
    if !matches!(package.source, PackageSource::Formula(_)) {
        return None;
    }
    let field = |key: &str| package.metadata[key].as_str()
        .filter(|s| !s.is_empty() && s.len() <= 2048 && !s.chars().any(char::is_control))
        .map(str::to_owned);
    Some(TapMetadata { desc: field("desc"), homepage: field("homepage") })
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Identity {
    pub recipe: String,
    pub name: String,
    pub version: String,
    pub bottle_url: String,
    pub bottle_digest: String,
    pub bottle_tag: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version_scheme: Option<u64>,
    pub metadata_digest: String,
    pub dependencies: Vec<Dependency>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preparation_digest: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub preparation_notices: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tap_conflicts: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tap_metadata: Option<TapMetadata>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub service: Option<service::BottleService>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub formula_review: Option<crate::tap::homebrew::FormulaReview>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cask_binaries: Option<BTreeMap<String,String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub postgresql_links: Option<bool>,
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
    pub owner_writable: Option<bool>,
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

fn await_approval(mut input: impl std::io::Read) -> Result<(bool, std::collections::BTreeSet<String>)> {
    let mut approval = [0u8];
    input.read_exact(&mut approval)?;
    match approval {
        [1] => Ok(Default::default()),
        [2] | [3] => {
            let mut bytes = Vec::new();
            std::io::BufRead::read_until(&mut std::io::BufReader::new(input.take(4097)), b'\n', &mut bytes)?;
            if bytes.len() > 4096 { return Err("oversized hook selection".into()); }
            Ok((approval == [3], serde_json::from_slice(&bytes)?))
        }
        _ => Err("preparation was not approved".into()),
    }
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
    if matches!(package.source, PackageSource::Formula(_) | PackageSource::Cask(_)) { return Ok(()); }
    if package.source != PackageSource::Homebrew {
        return Err("Isotopes use their reviewed source; bottle preparation cannot replace gh".into());
    }
    if matches!(package.formula.name.as_str(), "mise" | "uv") {
        package.archive()?;
        return Ok(());
    }
    package.formula.post_install_steps = hooks::validate(&package.formula.name, &package.metadata)?;
    hooks::notices(&package.formula.post_install_steps)?;
    Ok(())
}

fn tap_conflicts(package: &crate::catalog::Package) -> Result<Vec<String>> {
    if matches!(package.source, PackageSource::Formula(_)) {
        Ok(serde_json::from_value(package.metadata["conflicts"].clone())?)
    } else if let PackageSource::Cask(cask) = &package.source {
        Ok(cask.conflicts.clone())
    } else { Ok(Vec::new()) }
}

fn declarations(package: &crate::catalog::Package) -> Result<(Option<BTreeMap<String,String>>, Vec<String>)> {
    match &package.source {
        PackageSource::Formula(archive) => {
            let qualified=crate::tap::homebrew::qualified(&package.formula.name).ok_or("invalid qualified name")?;
            let mode = if package.metadata["xcode_build"] == true { "with the selected Xcode in an offline sandbox" }
                else if crate::tap::build_dependencies::roots(package)?.is_empty() { "in a file-only sandbox" }
                else { "with temporary build tools in an offline sandbox" };
            let mut notices=vec![format!("Run {qualified} from {} {mode}.",archive.tag),
                format!("Download {}. Review the staged files and public destinations before publication.",archive.url),
                "The formula may invoke verified archive executables in a separate offline sandbox.".to_owned()];
            if package.formula.dependencies.iter().any(|name| crate::tap::python::version(name).is_some()) { notices.push("Python builds may run the selected interpreter in an offline sandbox.".into()); }
            if package.metadata["service"]==true {notices.push("The formula declares a service. Installation does not start it.".into())}
            if package.metadata["tap_cask_binaries"].is_object() {
                notices.extend(serde_json::from_value::<Vec<String>>(package.metadata["cask_notices"].clone())?);
            }
            Ok((None,notices))
        }
        PackageSource::Cask(cask) => Ok((Some(cask.binaries.clone()), cask.notices.clone())),
        PackageSource::Homebrew if package.formula.name == "mise" => Ok((None, vec![crate::mise::NOTICE.into()])),
        PackageSource::Homebrew if package.formula.name == "uv" => Ok((None, vec![
            "Install signed uv and uvx from Astral. Bru reviews explicit Python installs. Automatic downloads remain user-managed.".into()
        ])),
        _ => Ok((None, hooks::notices(&package.formula.post_install_steps)?)),
    }
}

pub async fn prepare(names: &[String], output: &Path, commands: &mut crate::tap::homebrew::Jobs) -> Result<()> {
    if unsafe { libc::geteuid() == 0 || libc::geteuid() != libc::getuid() } {
        return Err("preparation requires an unprivileged identity".into());
    }
    if crate::preparation_sandbox::active() {
        let rust = output.with_file_name("rustup-request.json");
        if rust.exists() {
            return rustup::prepare(serde_json::from_reader(fs::File::open(rust)?)?, names, output);
        }
        let python = output.with_file_name("uv-request.json");
        if python.exists() {
            return uv::prepare(serde_json::from_reader(fs::File::open(python)?)?, names, output);
        }
        let go = output.with_file_name("go-request.json");
        if go.exists() {
            return go::prepare(serde_json::from_reader(fs::File::open(go)?)?, names, output);
        }
        let request = output.with_file_name("npm-request.json");
        if request.exists() {
            return npm::prepare(serde_json::from_slice(&fs::read(request)?)?, names, output);
        }
    }
    let mut catalog = Catalog::new()?;
    if let Err(error) = commands.resolve(&mut catalog).await {
        if let Some(name) = commands.resolving.take() {
            let packages = catalog.dynamic.into_values().collect::<Vec<_>>();
            check_inputs(names, &packages, &BTreeMap::from([(name, error.to_string())]))?;
        }
        return Err(error);
    }
    let mut sources = BTreeMap::new();
    let mut core_directories = BTreeMap::new();
    if crate::preparation_sandbox::active() {
        #[derive(Deserialize)]
        struct Installed { name: String, source: String, path: String }
        #[derive(Deserialize)]
        struct Inventory { packages: Vec<Installed> }
        let inventory: Inventory = serde_json::from_reader(fs::File::open(output.with_file_name("inventory.json"))?)?;
        for package in inventory.packages {
            if package.source == "homebrew/core" {
                let directory = Path::new(&package.path).file_name().and_then(|s| s.to_str())
                    .ok_or("invalid installed package path")?;
                core_directories.insert(package.name.clone(), directory.to_owned());
            }
            sources.insert(package.name, package.source);
        }
    }
    prepare_using(&catalog, names, &sources, &core_directories, output, commands).await
}

fn check_inputs(names: &[String], packages: &[crate::catalog::Package], failures: &BTreeMap<String, String>) -> Result<()> {
    if failures.is_empty() { return Ok(()); }
    crate::cancel::check()?;
    let mut blocked = failures.clone();
    loop {
        let count = blocked.len();
        for package in packages {
            let name = &package.formula.name;
            if blocked.contains_key(name) { continue; }
            for dep in package.formula.runtime_dependencies() {
                if let Some(reason) = blocked.get(&dep) {
                    blocked.insert(name.clone(), format!("{dep}: {reason}"));
                    break;
                }
            }
        }
        if blocked.len() == count { break; }
    }
    let roots: Vec<_> = names.iter().filter(|name| blocked.contains_key(*name)).cloned().collect();
    if roots.is_empty() { return Err("unattributed resolution failure".into()); }
    // The parent reads the final 16 KiB of the log. Never truncate the
    // requested names that distinguish a local rejection from a fatal error.
    let mut report = format!("Affected packages: {}", roots.join(", "));
    for name in &roots {
        let detail = format!("\n{name}: {}", failure_reason_text(&blocked[name]));
        if report.len() + detail.len() > 15 * 1024 { break; }
        report.push_str(&detail);
    }
    Err(report.into())
}

pub(crate) async fn prepare_using(catalog: &Catalog, names: &[String], sources: &BTreeMap<String, String>,
                                  core_directories: &BTreeMap<String, String>, output: &Path, commands: &mut crate::tap::homebrew::Jobs) -> Result<()> {
    let (packages, failures) = catalog.batch_inputs(names, sources, false).await?;
    check_inputs(names, &packages, &failures)?;
    let installed = crate::preparation_sandbox::active().then_some(Path::new("/opt/bru/pkg"));
    let mut retained = BTreeMap::new();
    if let Some(store) = installed {
        for package in &packages {
            if let Some(selected) = installed_dependency(store, names, core_directories, package)? {
                retained.insert(package.formula.name.clone(), selected);
            }
        }
    }
    // Only the runtime closure above is offered for publication. Stage verified
    // core build tools first so a shared dependency is prepared exactly once.
    let roots = packages.iter().filter(|p| matches!(p.source, PackageSource::Formula(_)))
        .map(crate::tap::build_dependencies::roots).collect::<Result<Vec<_>>>()?
        .into_iter().flatten().collect::<std::collections::BTreeSet<_>>();
    let published: std::collections::BTreeSet<_> = packages.iter().map(|p| p.formula.name.clone()).collect();
    let mut ordered = Vec::new();
    if !roots.is_empty() {
        let (tools, failures) = catalog.batch_inputs(&roots.into_iter().collect::<Vec<_>>(), &BTreeMap::new(), true).await?;
        if !failures.is_empty() {
            let mut graph = packages.clone();
            for package in &mut graph {
                if matches!(package.source, PackageSource::Formula(_)) {
                    package.formula.dependencies.extend(crate::tap::build_dependencies::roots(package)?);
                }
            }
            graph.extend(tools);
            check_inputs(names, &graph, &failures)?;
            return Err("unattributed build tool failure".into());
        }
        for tool in tools {
            if let Some(shared) = packages.iter().find(|p| p.formula.name == tool.formula.name)
                && (shared.source != tool.source || shared.archive()?.sha256 != tool.archive()?.sha256) {
                return Err(format!("inconsistent build and runtime selection for {}", tool.formula.name).into());
            }
            ordered.push(tool);
        }
    }
    let tools: std::collections::BTreeSet<_> = ordered.iter().map(|p| p.formula.name.clone()).collect();
    let private: std::collections::BTreeSet<_> = tools.difference(&published).cloned().collect();
    if crate::preparation_sandbox::active() || commands.review_downloads || commands.review_inputs {
        use futures::StreamExt;
        use crate::tap::review::Input;
        let mut taps = Vec::new();
        let mut primary = Vec::new();
        for package in packages.iter().rev().filter(|p| !retained.contains_key(&p.formula.name)) {
            let archive = package.archive()?;
            let url = if package.metadata["git_revision"].is_string() {
                crate::tap::git::discovery_url(&archive.url)?
            } else { reqwest::Url::parse(&archive.url)? };
            let name = package.formula.name.clone();
            let inputs = commands.known.entry(name.clone()).or_default();
            inputs.push(Input::new(&url, &archive.sha256));
            inputs.extend(crate::tap::git::planned_mirrors(&name, &archive.sha256)?);
            if let Some(resources) = package.metadata["python_resources"].as_array() {
                for res in resources {
                    inputs.push(Input::new(&reqwest::Url::parse(res["url"].as_str().ok_or("missing resource URL")?)?,
                        res["sha256"].as_str().ok_or("missing resource digest")?));
                }
            }
            let probes = if matches!(package.source, PackageSource::Formula(_)) { &mut taps } else { &mut primary };
            probes.push((name, archive.sha256, url, package.metadata["git_revision"].is_string()));
        }
        // Redirects on tap archives require consent. A large core graph must
        // never exhaust the probe budget before a tap even gets a slot.
        for (batch, seconds) in [(taps, 15), (primary, 3)] {
            let mut probes = futures::stream::iter(batch.into_iter().map(|(name,pin,url,git)| async move {
                let (chain, size) = crate::tap::homebrew::probe(url).await?;
                Some((name,pin,chain,if git { None } else { size }))
            })).buffer_unordered(6);
            let _ = tokio::time::timeout(std::time::Duration::from_secs(seconds), async {
                while let Some(result) = probes.next().await {
                    if let Some((name,pin,chain,size)) = result {
                        if let Some(bytes) = size { commands.reviewed_sizes.insert((name.clone(),pin.clone()),bytes); }
                        if let Some(origin) = chain.first() {
                            for url in chain.iter().skip(1) {
                                commands.known.entry(name.clone()).or_default().push(Input { url:url.clone(), pin:pin.clone(), origin:Some(origin.clone()) });
                            }
                        }
                    }
                }
            }).await;
        }
        let selection = packages.iter().map(|package| {
            if let Some((id, _)) = retained.get(&package.formula.name) {
                return Ok(serde_json::json!({
                    "retained":true, "name":id.name, "version":id.version, "bottle_url":id.bottle_url,
                    "bottle_digest":id.bottle_digest, "bottle_tag":id.bottle_tag,
                    "version_scheme":id.version_scheme, "metadata_digest":id.metadata_digest, "keg_only":id.keg_only,
                    "dependencies":id.dependencies.iter().map(|d| &d.name).collect::<Vec<_>>(),
                    "service":id.service, "notices":id.preparation_notices, "tap_conflicts":id.tap_conflicts, "tap_metadata":id.tap_metadata, "cask_binaries":id.cask_binaries,
                    "postgresql_links":id.postgresql_links
                }));
            }
            let bottle = package.archive()?;
            let (binaries, notices) = declarations(package)?;
            let mut build_inputs = Vec::new();
            let mut pending = if matches!(package.source, PackageSource::Formula(_)) { crate::tap::build_dependencies::roots(package)? } else { Vec::new() };
            let mut seen = std::collections::BTreeSet::new();
            while let Some(name) = pending.pop() {
                if !seen.insert(name.clone()) { continue; }
                let tool = ordered.iter().find(|t| t.formula.name == name).ok_or("missing resolved build tool")?;
                pending.extend(tool.formula.runtime_dependencies());
                if private.contains(&name) {
                    let bottle = tool.archive()?;
                    build_inputs.push(Input::new(&reqwest::Url::parse(&bottle.url)?, &bottle.sha256));
                }
            }
            Ok(serde_json::json!({
                "retained": false, "download_bytes": commands.reviewed_sizes.get(&(package.formula.name.clone(), bottle.sha256.clone())),
                "name": package.formula.name, "version": package.formula.effective_version(),
                "bottle_url": bottle.url, "bottle_digest": bottle.sha256, "bottle_tag": bottle.tag,
                "version_scheme": package.metadata.get("version_scheme"), "metadata_digest": hash(&serde_json::to_vec(&package.metadata)?),
                "planned_inputs":commands.known.get(&package.formula.name), "git_revision":package.metadata.get("git_revision"),
                "formula_source":commands.source(&package.formula.name),
                "build_inputs":build_inputs,
                "formula_sha256": package.metadata.get("formula_sha256"), "post_install":package.metadata.get("post_install"),
                "dependencies": package.formula.runtime_dependencies(),
                "keg_only": package.formula.is_keg_only(),
                "service":service::definition(package), "notices": notices, "tap_conflicts": tap_conflicts(package)?, "tap_metadata": tap_metadata(package), "cask_binaries": binaries,
                "postgresql_links":hooks::postgresql_links(&package.formula.name, &package.metadata).then_some(true)
            }))
        }).collect::<Result<Vec<_>>>()?;
        let bytes = serde_json::to_vec(&selection)?;
        if bytes.len() > 8 * 1024 * 1024 { return Err("resolved plan exceeds size limit".into()); }
        let temporary = output.with_file_name("resolved.tmp");
        fs::write(&temporary, bytes)?;
        fs::rename(temporary, output.with_file_name("resolved.json"))?;
    }
    if crate::preparation_sandbox::active() {
        // Only the privileged parent holds the other end; no worker-writable approval file.
        (commands.batch, commands.selected_hooks) = await_approval(std::io::stdin())?;
        for name in &commands.selected_hooks {
            if !packages.iter().any(|p| p.formula.name == *name && p.metadata["post_install"].is_string()) {
                return Err("unknown post_install selection".into());
            }
        }
    }
    ordered.extend(packages.into_iter().filter(|p| !tools.contains(&p.formula.name)));
    let packages = ordered;
    let mut current = None;
    let result = prepare_packages(names, output, &packages, &private, installed, &retained, &mut current, commands).await;
    if result.is_err() {
        for name in &private {
            let path = output.join(format!("prepare-{name}"));
            if path.exists() { fs::remove_dir_all(path)?; }
        }
    }
    if commands.batch { return result; }
    result.map_err(|error| {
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

type RetainedBottles = BTreeMap<String, (Identity, String)>;

// An active core bottle at the resolved version/revision can satisfy a dependency
// across a bottle rebuild. Keep its real receipt identity in both halves of approval.
fn installed_dependency(store: &Path, roots: &[String], directories: &BTreeMap<String, String>,
                        package: &crate::catalog::Package) -> Result<Option<(Identity, String)>> {
    let name = &package.formula.name;
    let version = package.formula.effective_version();
    let Some(directory) = directories.get(name) else { return Ok(None) };
    // The CA bundle is data-only and may have an installer-assigned revision.
    // The receipt below still has to match the upstream version and reviewed pin.
    if package.source != PackageSource::Homebrew ||
        (directory != &version && !(name == "ca-certificates" && directory.starts_with(&format!("{version}_")))) {
        return Ok(None);
    }
    crate::catalog::component(name)?;
    crate::catalog::component(&version)?;
    // Post-install output belongs to the installed generation. The sealer verifies
    // that tree against its receipt before publishing the dependent.
    crate::catalog::component(directory)?;
    let path = store.join(name).join(directory).join(".irnbru-receipt.json");
    let file = fs::File::open(path)?;
    if file.metadata()?.len() > 128 * 1024 * 1024 { return Err("installed manifest exceeds size limit".into()); }
    #[derive(Deserialize)]
    struct Receipt { identity: String }
    let receipt: Receipt = serde_json::from_reader(std::io::BufReader::new(file))?;
    let id: Identity = serde_json::from_str(&receipt.identity)?;
    // A reviewed hook is tied to its bottle even when another package pulls it in.
    let exact_bottle = roots.contains(name) || package.has_reviewed_core_pin();
    let archive = package.archive()?;
    if id.recipe != "full-bottle-v7" || &id.name != name || id.version != version ||
        (exact_bottle && (id.bottle_digest != archive.sha256 || id.bottle_url != archive.url)) ||
        id.bottle_tag != archive.tag || id.keg_only != package.formula.is_keg_only() ||
        id.postgresql_links != hooks::postgresql_links(name, &package.metadata).then_some(true) ||
        id.cask_binaries.is_some() || id.preparation_digest.is_none() ||
        id.dependencies.iter().map(|d| &d.name).collect::<std::collections::BTreeSet<_>>() !=
            package.formula.runtime_dependencies().iter().collect() {
        return Ok(None);
    }
    Ok(Some((id, directory.clone())))
}

// Only the isolated installer accepts manifest-only output. Its sealer independently
// compares the protected receipt and verifies the installed tree before activation.
fn reusable_manifest(installed: &Path, expected: &Identity, require_same_metadata: bool) -> Result<Option<Vec<u8>>> {
    let path = installed.join(".irnbru-receipt.json");
    let file = match fs::File::open(&path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    let mut bytes = Vec::new();
    file.take(128 * 1024 * 1024 + 1).read_to_end(&mut bytes)?;
    if bytes.len() > 128 * 1024 * 1024 { return Err("installed manifest exceeds size limit".into()); }
    let mut receipt: serde_json::Value = serde_json::from_slice(&bytes)?;
    let encoded = receipt["identity"].as_str().ok_or("missing installed identity")?;
    let mut identity: serde_json::Value = serde_json::from_str(encoded)?;
    let mut wanted = serde_json::to_value(expected)?;
    // Before preparation the caller has only the immutable bottle inputs. After
    // running the hooks, require the computed preparation digest to match too.
    if expected.preparation_digest.is_none() {
        wanted["preparation_digest"] = identity["preparation_digest"].clone();
    }
    if expected.recipe == "homebrew-formula-v1" && expected.preparation_digest.is_none() {
        if !identity["formula_review"].is_object() || identity["metadata_digest"] != expected.metadata_digest {
            return Ok(None);
        }
        wanted["formula_review"] = identity["formula_review"].clone();
    }
    if !require_same_metadata { wanted["metadata_digest"] = identity["metadata_digest"].clone(); }
    if identity != wanted || !identity["preparation_digest"].is_string() { return Ok(None); }
    if identity["metadata_digest"] != expected.metadata_digest {
        identity["metadata_digest"] = expected.metadata_digest.clone().into();
        receipt["identity"] = serde_json::to_string(&identity)?.into();
        bytes = serde_json::to_vec(&receipt)?;
    }
    // Only the installer selects the final directory, even on receipt reuse.
    if expected.name == "ca-certificates"
        && receipt.as_object_mut().and_then(|r| r.remove("installDirectory")).is_some() {
        bytes = serde_json::to_vec(&receipt)?;
    }
    Ok(Some(bytes))
}

// An older installed version cannot satisfy an upgrade. Only the target
// generation needs the receipt check in stage() before deciding to download.
fn can_prefetch(package: &crate::catalog::Package, installed: Option<&Path>, retained: &RetainedBottles) -> bool {
    let name = &package.formula.name;
    matches!(package.source, PackageSource::Homebrew) && !retained.contains_key(name)
        && !installed.is_some_and(|store| store.join(name).join(package.formula.effective_version()).exists())
}

async fn prepare_packages<'a>(names: &[String], output: &Path, packages: &'a [crate::catalog::Package],
                              private: &std::collections::BTreeSet<String>, installed: Option<&Path>, retained: &RetainedBottles, current: &mut Option<&'a str>, commands: &mut crate::tap::homebrew::Jobs) -> Result<()> {
    fs::create_dir(output)?;
    fs::set_permissions(output, fs::Permissions::from_mode(0o700))?;
    let output = output.canonicalize()?;
    use futures::StreamExt;
    let output = output.as_path();
    let mut state = Staging::default();
    let mut failures = BTreeMap::new();
    // Fill the registry window. Ordered buffering also bounds completed scratch
    // directories waiting behind a slow dependency.
    // Consume in dependency order. Never prefetch tap inputs or reusable kegs.
    let mut registry = StreamingDownloader::default().with_bottle_limits();
    registry.set_cancellation(crate::cancel::requested);
    let registry = &registry;
    let mut downloads = futures::stream::iter(packages.iter().map(|package| async move {
        if can_prefetch(package, installed, retained) {
            extract_bottle(package, output, registry).await.map(Some)
        } else { Ok(None) }
    })).buffered(StreamingDownloader::MAX_IN_FLIGHT);
    for (index, package) in packages.iter().enumerate() {
        let name = &package.formula.name;
        *current = Some(name);
        crate::cancel::check()?;
        let position = format!("{} of {}", index + 1, packages.len());
        if matches!(package.source, PackageSource::Formula(_)) {
            progress(output, &format!("Preparing tap formula {name} ({position})…"));
        } else {
            progress(output, &format!("Downloading and verifying {name} ({position})…"));
        }
        let archive = downloads.next().await.expect("one result per package");
        let result = match archive {
            Err(error) => Err(error),
            Ok(dir) => state.stage(package, output, private, installed, retained, commands, dir, &position).await,
        };
        match result {
            Ok(identity) => { state.identities.insert(name.clone(), identity); }
            Err(error) => {
                crate::cancel::check()?;
                if !commands.batch { return Err(error); }
                failures.insert(name.clone(), failure_reason(error.as_ref()));
            }
        }
    }
    for name in private {
        if state.identities.remove(name).is_some() {
            fs::remove_dir_all(output.join(format!("prepare-{name}")))?;
        }
    }
    let remaining: Vec<_> = packages.iter().filter(|p| state.identities.contains_key(&p.formula.name)
        && !state.reused.contains_key(&p.formula.name)).collect();
    for (index, package) in remaining.iter().enumerate() {
        let name = &package.formula.name;
        *current = Some(name);
        crate::cancel::check()?;
        let position = format!("{} of {}", index + 1, remaining.len());
        progress(output, &format!("Finalizing {name} ({position})…"));
        if let Err(error) = state.finalize(package, output, installed, &position) {
            crate::cancel::check()?;
            if !commands.batch { return Err(error); }
            failures.insert(name.clone(), failure_reason(error.as_ref()));
        }
    }
    *current = None;
    write_plan(output, names, &state.identities, &failures, commands.batch)
}

fn write_plan(output: &Path, names: &[String], identities: &BTreeMap<String, Identity>,
              failures: &BTreeMap<String, String>, batch: bool) -> Result<()> {
    // Only publish the runtime closure of complete roots. A failed root
    // cannot strand its private tools or otherwise unused dependencies.
    let mut live = std::collections::BTreeSet::new();
    let mut skipped = BTreeMap::new();
    for root in names {
        crate::cancel::check()?;
        let mut closure = std::collections::BTreeSet::new();
        let mut pending = vec![root];
        while let Some(name) = pending.pop() {
            if let Some(reason) = failures.get(name) {
                skipped.insert(root, format!("{name}: {reason}"));
                break;
            }
            if closure.insert(name) {
                let Some(identity) = identities.get(name) else {
                    let message = format!("Package {name} is missing from the prepared graph for {root}");
                    if !batch { return Err(message.into()); }
                    skipped.insert(root, message);
                    break;
                };
                pending.extend(identity.dependencies.iter().map(|d| &d.name));
            }
        }
        if !skipped.contains_key(root) { live.extend(closure); }
    }
    if live.is_empty() {
        let reason = skipped.values().next().ok_or("No packages requested")?;
        return Err(format!("Affected packages: {}\n{reason}", names.join(", ")).into());
    }
    let generations = live.into_iter().map(|name| (name, &identities[name].version)).collect::<BTreeMap<_, _>>();
    fs::write(output.join("plan.json"), serde_json::to_vec(&serde_json::json!({
        "format": 1, "requested": names, "generations": generations, "skipped": skipped,
    }))?)?;
    Ok(())
}

fn failure_reason(error: &dyn std::error::Error) -> String {
    failure_reason_text(&error.to_string())
}

fn failure_reason_text(error: &str) -> String {
    error.lines().next().unwrap_or("Preparation failed")
        .chars().filter(|c| !c.is_control()).take(240).collect()
}

async fn extract_bottle(package: &crate::catalog::Package, output: &Path, registry: &StreamingDownloader) -> Result<tempfile::TempDir> {
    let bottle = package.archive()?;
    let mut downloader = if matches!(package.source, PackageSource::Cask(_)) || matches!(bottle.tag.as_str(), crate::uv::TAG | crate::mise::TAG) {
        StreamingDownloader::public_archive().with_bottle_limits()
    } else {
        registry.clone()
    };
    downloader.set_cancellation(crate::cancel::requested);
    Ok(downloader.extract(&bottle.url, &bottle.sha256, &package.formula.name, Arc::new(|_| {}), output).await?)
}

#[derive(Default)]
struct Staging {
    identities: BTreeMap<String, Identity>,
    reused: BTreeMap<String, std::path::PathBuf>,
    writable_paths: BTreeMap<String, std::collections::HashSet<String>>,
    serialized: BTreeMap<String, String>,
}

impl Staging {
    async fn stage(&mut self, package: &crate::catalog::Package, output: &Path,
                   private: &std::collections::BTreeSet<String>, installed: Option<&Path>,
                   retained: &RetainedBottles, commands: &mut crate::tap::homebrew::Jobs,
                   archive: Option<tempfile::TempDir>, position: &str) -> Result<Identity> {
        let Self { identities, reused, writable_paths, serialized } = self;
        if let Some((selected, directory)) = retained.get(&package.formula.name) {
            let dir = installed.ok_or("missing installed store")?.join(&selected.name).join(directory);
            let receipt = reusable_manifest(&dir, selected, true)?.ok_or("selected dependency receipt changed")?;
            let rack = output.join("pkg").join(&selected.name);
            fs::create_dir_all(&rack)?;
            fs::write(rack.join(format!("{}.json", selected.version)), receipt)?;
            progress(output, &format!("Using installed {} {} ({position})", selected.name, selected.version));
            reused.insert(selected.name.clone(), dir);
            return Ok(selected.clone());
        }
        let bottle = package.archive()?;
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
        let (cask_binaries, preparation_notices) = declarations(package)?;
        let mut identity = Identity {
            recipe: if matches!(package.source, PackageSource::Formula(_)) { "homebrew-formula-v1" } else if cask_binaries.is_some() { "binary-cask-v1" } else { "full-bottle-v7" }.into(),
            name: package.formula.name.clone(),
            version: package.formula.effective_version(),
            bottle_url: bottle.url.clone(),
            bottle_digest: bottle.sha256.clone(),
            bottle_tag: bottle.tag.clone(),
            version_scheme: package.metadata["version_scheme"].as_u64(),
            metadata_digest: hash(&serde_json::to_vec(&package.metadata)?),
            dependencies,
            service: service::definition(package), formula_review: None, cask_binaries, preparation_notices, tap_conflicts: tap_conflicts(package)?, tap_metadata: tap_metadata(package),
            postgresql_links: hooks::postgresql_links(&package.formula.name, &package.metadata).then_some(true),
            preparation_digest: None,
            keg_only: package.formula.is_keg_only(),
        };
        if let Some(store) = installed.filter(|_| !private.contains(&identity.name)) {
            crate::catalog::component(&identity.version)?;
            // Hooks can derive output from a dependency's example configuration.
            let installed = store.join(&identity.name).join(&identity.version);
            let steps = &package.formula.post_install_steps;
            let reads_dependencies = !identity.dependencies.is_empty() && steps.iter().any(|step| {
                matches!(step.action, zb_core::StepAction::Symlink { source_glob: false, .. })
            });
            let reviewed_script = steps.len() == 1 && script_exemptions::find(&identity.name, &steps[0]).is_ok();
            let require_same_metadata = !steps.is_empty() && !reviewed_script;
            if !package.metadata["post_install"].is_string() && !reads_dependencies
                && let Some(bytes) = reusable_manifest(&installed, &identity, require_same_metadata)?
            {
                let rack = output.join("pkg").join(&identity.name);
                fs::create_dir_all(&rack)?;
                fs::write(rack.join(format!("{}.json", identity.version)), bytes)?;
                progress(output, &format!("Using installed {} {} ({position})", identity.name, identity.version));
                reused.insert(identity.name.clone(), installed);
                return Ok(identity);
            }
        }
        let staged = output.join(format!("prepare-{}", package.formula.name));
        let mut writable = std::collections::HashSet::new();
        if matches!(package.source, PackageSource::Formula(_)) {
            let mut review = commands.prepare(package, &staged, |roots| {
                crate::tap::build_dependencies::Closure::staged(roots, identities, output, reused)
            }).await?;
            let roots = crate::tap::build_dependencies::roots(package)?;
            let tools = crate::tap::build_dependencies::Closure::staged(&roots, identities, output, reused)?;
            for name in tools.0.keys() {
                let tool = &identities[name];
                review.record_tool(&tool.bottle_url, &tool.bottle_digest)?;
            }
            if review.git_revision.is_some() { identity.bottle_digest = review.downloads[0].sha256.clone(); }
            identity.formula_review = Some(review);
        } else if let PackageSource::Cask(cask) = &package.source
            && let Some(source) = &cask.standalone
        {
            fs::create_dir(&staged)?;
            crate::tap::homebrew::download_executable(&bottle.url, &bottle.sha256, &staged.join(source)).await?;
        } else {
            let extracted = match archive {
                Some(dir) => dir,
                None => extract_bottle(package, output, &StreamingDownloader::default().with_bottle_limits()).await?,
            };
            if identity.bottle_tag == crate::mise::TAG {
                crate::mise::stage(extracted.path(), &staged)?;
            } else if identity.bottle_tag == crate::uv::TAG {
                let bin = staged.join("bin");
                fs::create_dir_all(&bin)?;
                for tool in ["uv", "uvx"] {
                    fs::rename(extracted.path().join("uv-aarch64-apple-darwin").join(tool), bin.join(tool))?;
                }
            } else if let Some(commands) = &identity.cask_binaries {
                fs::rename(extracted.path(), &staged)?;
                for source in commands.values() {
                    let path = staged.join(source);
                    if path.canonicalize()? != path || !path.is_file() || path.metadata()?.mode() & 0o111 == 0 {
                        return Err(format!("invalid cask executable: {source}").into());
                    }
                }
            } else {
                let source = extracted
                    .path()
                    .join(&package.formula.name)
                    .join(package.formula.effective_version());
                if source.canonicalize()? != source || !source.is_dir() {
                    return Err("unexpected extracted package root".into());
                }
                progress(output, &format!("Preparing {} ({position})…", package.formula.name));
                fs::rename(source, &staged)?;
                let _ = manifest(&staged, "{}")?;
                documentation::verify(&identity.name, &package.metadata, &staged)?;
                data_stores::verify(&identity.name, &package.metadata, &staged)?;
                manual_services::prepare(&identity.name, &package.metadata, &staged)?;
                let clang_link = llvm::detach_clang_config_link(&staged, &package.formula.post_install_steps)?;
                stage_defaults(&staged)?;
                reviewed_hooks::stage(&identity.name, &staged)?;
                data_stores::stage_defaults(&identity.name, &package.metadata, &staged)?;
                if let Some(version) = legacy_python::reviewed(&identity.name, &package.metadata) {
                    legacy_python::bootstrap(&staged, &identity.name, version)?;
                }
                hooks::dependency_inputs(
                    &package.formula.name,
                    &package.formula.effective_version(),
                    &staged,
                    &package.formula.post_install_steps,
                    &identity.dependencies
                        .iter()
                        .map(|d| reused.get(&d.name).cloned().unwrap_or_else(|| output.join(format!("prepare-{}", d.name))))
                        .collect::<Vec<_>>(),
                )?;
                writable = hooks::prepare_files(
                    &package.formula.name,
                    &package.formula.effective_version(),
                    &staged,
                    &package.formula.post_install_steps,
                    script_exemptions::approved_digest(package)?,
                )?;
                if identity.name == "ruby" {
                    hooks::prepare_ruby_dylib(&package.metadata, &staged)?;
                }
                if php::reviewed(&identity.name, &package.metadata) {
                    php::configure(&staged, &identity.name, &identity.version, bottle.build_prefix())?;
                }
                if identity.name == "composer" {
                    php::prepare_composer(&staged, bottle.build_prefix())?;
                }
                if clang_link {
                    llvm::restore_clang_config_link(&staged)?;
                }
                normalize_examples(&staged)?;
                if identity.name == "hunspell" {
                    let dictionaries = staged.join("share/hunspell");
                    if fs::symlink_metadata(staged.join("share")).is_ok_and(|info| info.is_dir())
                        && fs::read_link(&dictionaries).ok().as_deref() == Some(Path::new("../../../../share/hunspell")) {
                        // The runtime now searches the shared directory directly.
                        fs::remove_file(dictionaries)?;
                    }
                }
                if identity.name == "qt" {
                    let dependencies = identity.dependencies.iter().map(|dep| {
                        let root = reused.get(&dep.name).cloned()
                            .unwrap_or_else(|| output.join(format!("prepare-{}", dep.name)));
                        (dep.name.as_str(), root)
                    }).collect::<Vec<_>>();
                    qt::retarget(&staged, &dependencies)?;
                }
                if package.formula.name == "ca-certificates" {
                    hooks::order_ca_bundle(&staged, &package.formula.effective_version())?;
                }
            }
        }
        let mut prepared = manifest(&staged, "{}")?;
        let mut selected = std::collections::HashSet::new();
        if !writable.is_empty() {
            for entry in &mut prepared.entries {
                if entry.kind != "file" { continue; }
                let info = fs::symlink_metadata(staged.join(&entry.path))?;
                if writable.contains(&(info.dev(), info.ino())) {
                    entry.owner_writable = Some(true);
                    selected.insert(entry.path.clone());
                }
            }
        }
        writable_paths.insert(identity.name.clone(), selected);
        identity.preparation_digest = Some(if identity.cask_binaries.is_some() || (identity.recipe == "homebrew-formula-v1") { hash(&serde_json::to_vec(&prepared)?) } else { hooks::digest(&staged, prepared)? });
        let bytes = serde_json::to_string(&identity)?;
        let identity_limit = if identity.formula_review.is_some() { 2 * 1024 * 1024 } else { 128 * 1024 };
        if bytes.len() > identity_limit {
            return Err("generation identity exceeds size limit".into());
        }
        serialized.insert(identity.name.clone(), bytes);
        if !crate::preparation_sandbox::active() { println!("Staged {} {}", identity.name, identity.version); }
        Ok(identity)
    }

    fn finalize(&self, package: &crate::catalog::Package, output: &Path, installed: Option<&Path>, position: &str) -> Result<()> {
        let Self { identities, serialized, writable_paths, .. } = self;
        let name = &package.formula.name;
        let identity = &identities[name];
        let version = &identity.version;
        let bottle = package.archive()?;
        // Catalog drift can require rerunning a recipe. Once its output is known,
        // reuse the verified retained generation rather than producing a second
        // set of machine-code signatures for the same prepared input.
        if let Some(store) = installed
            && let Some(bytes) = reusable_manifest(&store.join(name).join(version), identity, false)?
        {
            let rack = output.join("pkg").join(name);
            fs::create_dir_all(&rack)?;
            fs::write(rack.join(format!("{version}.json")), bytes)?;
            fs::remove_dir_all(output.join(format!("prepare-{name}")))?;
            progress(output, &format!("Using verified preparation of {name} {version} ({position})"));
            return Ok(());
        }
        let destination = output.join("pkg").join(name).join(version);
        fs::create_dir_all(destination.parent().unwrap())?;
        fs::rename(output.join(format!("prepare-{name}")), &destination)?;
        if identity.cask_binaries.is_none() && identity.recipe != "homebrew-formula-v1" && !matches!(identity.bottle_tag.as_str(), crate::uv::TAG | crate::mise::TAG) {
            let mut mappings = vec![
                (
                    output
                        .join(format!("prepare-{name}"))
                        .to_string_lossy()
                        .into_owned(),
                    format!("/opt/bru/pkg/{name}/{version}"),
                ),
                (
                    destination.join("etc").to_string_lossy().into_owned(),
                    zb_io::extraction::patch::macos::runtime_etc(name).into(),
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
            if matches!(name.as_str(), "nethack" | "jnethack") {
                for prefix in [bottle.build_prefix(), "@@HOMEBREW_PREFIX@@"] {
                    mappings.push((format!("{prefix}/share/{name}"), format!("/var/games/{name}")));
                }
            }
            if name == "dbus" {
                // Binary relocation pads the directory prefix before the machine-id filename.
                for prefix in [bottle.build_prefix(), "@@HOMEBREW_PREFIX@@"] {
                    mappings.push((
                        format!("{prefix}/var/lib/dbus"),
                        "/opt/bru/etc/dbus-1".into(),
                    ));
                }
            }
            if name == "hunspell" && fs::symlink_metadata(destination.join("share/hunspell"))
                .is_err_and(|error| error.kind() == std::io::ErrorKind::NotFound) {
                for cellar in [format!("{}/Cellar", bottle.build_prefix()), "@@HOMEBREW_CELLAR@@".into()] {
                    mappings.push((
                        format!("{cellar}/hunspell/{version}/share/hunspell"),
                        "/opt/bru/share/hunspell".into(),
                    ));
                }
            }
            if name == "texinfo" {
                for cellar in [format!("{}/Cellar", bottle.build_prefix()), "@@HOMEBREW_CELLAR@@".into()] {
                    mappings.push((
                        format!("{cellar}/texinfo/{version}/share/info"),
                        "/opt/bru/share/info".into(),
                    ));
                }
            }
            if name == "fastlane"
                && identity.dependencies.iter().any(|dependency| dependency.name == "ruby")
                && let Some((abi, _)) = identities.get("ruby").and_then(|ruby| ruby.version.rsplit_once('.'))
            {
                // The bottled gems use the versioned Ruby install name. Fastlane
                // declares ruby, so use that keg only for the matching ABI.
                for prefix in [bottle.build_prefix(), "@@HOMEBREW_PREFIX@@"] {
                    mappings.push((
                        format!("{prefix}/opt/ruby@{abi}/lib/libruby.{abi}.dylib"),
                        format!("/opt/bru/opt/ruby/lib/libruby.{abi}.dylib"),
                    ));
                }
            }
            if (matches!(name.as_str(), "bazel" | "kafka" | "planetiler") || name.starts_with("bazel@"))
                && let Some(jdk) = identity.dependencies.iter().find(|dependency| {
                    dependency.name == "openjdk" || dependency.name.starts_with("openjdk@")
                })
            {
                let home = format!("/opt/bru/opt/{}/libexec/openjdk.jdk/Contents/Home", jdk.name);
                // Java launchers use the placeholder inside ${JAVA_HOME:-...}.
                mappings.extend([
                    ("@@HOMEBREW_JAVA@@}".into(), format!("{home}}}")),
                    ("@@HOMEBREW_JAVA@@".into(), home),
                ]);
            }
            progress(output, &format!("Relocating and verifying {name} ({position})…"));
            zb_io::extraction::patch::macos::relocate_prepared_keg(
                &destination,
                name,
                version,
                bottle.build_prefix(),
                mappings.clone(),
            )?;
            reject_build_paths(&destination, &mappings, bottle.build_prefix())?;
            reviewed_hooks::sign_bundle(name, &destination)?;
        }
        let mut prepared = manifest(&destination, &serialized[name])?;
        for entry in &mut prepared.entries {
            if entry.kind == "file" && writable_paths[name].contains(&entry.path) {
                entry.owner_writable = Some(true);
            }
        }
        let manifest_bytes = serde_json::to_vec(&prepared)?;
        if manifest_bytes.len() > 128 * 1024 * 1024 {
            return Err("prepared manifest exceeds size limit".into());
        }
        fs::write(destination.with_file_name(format!("{version}.json")), manifest_bytes)?;
        if !crate::preparation_sandbox::active() { println!("Prepared {name} {} ({version})", identity.version); }
        Ok(())
    }
}

// Collect bottle defaults before post-install steps run.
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
    for name in ["var"] {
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

pub(crate) fn safe_path(path: &str) -> bool {
    !path.is_empty()
        && path.len() <= 1024
        && !path.bytes().any(|b| b < 32 || b == 127)
        && path
            .split('/')
            .all(|s| !s.is_empty() && s != "." && s != ".." && s.len() <= 255)
        && !path.split('/').next().is_some_and(|root| root.eq_ignore_ascii_case(".irnbru-receipt.json"))
}

pub fn manifest(root: &Path, identity: &str) -> Result<Manifest> {
    manifest_with_limit(root, identity, 1_000_000)
}

fn manifest_with_limit(root: &Path, identity: &str, max_entries: usize) -> Result<Manifest> {
    let mut entries = Vec::new();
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
        if !safe_path(&path) || entries.len() >= max_entries {
            return Err("unsafe or oversized package tree".into());
        }
        let info = fs::symlink_metadata(entry.path())?;
        let mut item = Entry {
            path,
            kind: String::new(),
            digest: None,
            size: None,
            executable: None,
            owner_writable: None,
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

pub(crate) fn reject_build_paths(
    root: &Path,
    mappings: &[(String, String)],
    build_prefix: &str,
) -> Result<()> {
    check_relocated_paths(root, mappings, build_prefix, None).map(|_| ())
}

pub(crate) fn check_relocated_paths(
    root: &Path,
    mappings: &[(String, String)],
    build_prefix: &str,
    keg_alias: Option<&str>,
) -> Result<bool> {
    let mut alias_used = false;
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
        forbidden.iter().copied().chain(keg_alias)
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
            if index == forbidden.len() {
                alias_used = true;
                continue;
            }
            return Err(format!(
                "{}: unresolved runtime path {}",
                entry.path().display(),
                forbidden[index]
            )
            .into());
        }
    }
    Ok(alias_used)
}

#[cfg(test)]
mod tests {
    #[test]
    fn preparation_requires_parent_approval_byte() {
        assert!(super::await_approval(&b""[..]).is_err());
        assert!(super::await_approval(&b"0"[..]).is_err());
        assert!(!super::await_approval(&[1u8][..]).unwrap().0);
        assert!(!super::await_approval(&b"\x02[]\n"[..]).unwrap().0);
        assert!(super::await_approval(&b"\x03[]\n"[..]).unwrap().0);
        assert!(super::await_approval(&b"\x03"[..]).is_err());
    }

    #[tokio::test]
    async fn prefetch_upgrades_but_leave_target_generations_for_receipt_checks() {
        let store = tempfile::tempdir().unwrap();
        let package = crate::catalog::Catalog::for_update_test(String::new()).fetch("fontconfig").await.unwrap();
        let rack = store.path().join("fontconfig");
        let retained = BTreeMap::new();
        assert!(can_prefetch(&package, Some(store.path()), &retained));
        fs::create_dir_all(rack.join("older")).unwrap();
        assert!(can_prefetch(&package, Some(store.path()), &retained));
        fs::create_dir(rack.join(package.formula.effective_version())).unwrap();
        assert!(!can_prefetch(&package, Some(store.path()), &retained));
    }

    #[tokio::test]
    async fn reviewed_dependency_rejects_a_different_bottle_at_the_same_version() {
        let store = tempfile::tempdir().unwrap();
        let name = "fontconfig";
        let package = crate::catalog::Catalog::for_update_test(String::new()).fetch(name).await.unwrap();
        let archive = package.archive().unwrap();
        let version = package.formula.effective_version();
        let dir = store.path().join(name).join(&version);
        fs::create_dir_all(&dir).unwrap();
        let versions = BTreeMap::from([(name.to_owned(), version.clone())]);
        for (digest, accepted) in [(archive.sha256.as_str(), true), (&"0".repeat(64), false)] {
            let id = serde_json::json!({
                "recipe":"full-bottle-v7", "name":name, "version":version, "bottle_url":archive.url,
                "bottle_digest":digest, "bottle_tag":archive.tag, "metadata_digest":"b".repeat(64),
                "dependencies":package.formula.runtime_dependencies().iter().map(|d| serde_json::json!({"name":d})).collect::<Vec<_>>(),
                "preparation_digest":"a".repeat(64), "keg_only":package.formula.is_keg_only()
            });
            let receipt = serde_json::json!({"identity": id.to_string()});
            fs::write(dir.join(".irnbru-receipt.json"), receipt.to_string()).unwrap();
            assert_eq!(installed_dependency(store.path(), &[], &versions, &package).unwrap().is_some(), accepted);
        }
    }

    #[tokio::test]
    async fn retained_ca_revision_uses_active_receipt_without_assigning_a_destination() {
        let tmp = tempfile::tempdir().unwrap();
        let name = "ca-certificates";
        let package = crate::catalog::Catalog::for_update_test(String::new()).fetch(name).await.unwrap();
        let archive = package.archive().unwrap();
        let version = package.formula.effective_version();
        let directory = format!("{version}_2");
        let dir = tmp.path().join(name).join(&directory);
        fs::create_dir_all(&dir).unwrap();
        let id = serde_json::json!({
            "recipe":"full-bottle-v7", "name":name, "version":version, "bottle_url":archive.url,
            "bottle_digest":archive.sha256, "bottle_tag":archive.tag, "metadata_digest":"b".repeat(64),
            "dependencies":[], "preparation_digest":"a".repeat(64), "keg_only":false
        });
        let receipt = serde_json::json!({"format":1, "identity":id.to_string(), "entries":[], "installDirectory":directory});
        fs::write(dir.join(".irnbru-receipt.json"), receipt.to_string()).unwrap();
        let directories = BTreeMap::from([(name.to_owned(), directory.clone())]);
        let roots = vec![name.to_owned()];
        let selected = installed_dependency(tmp.path(), &roots, &directories, &package).unwrap().unwrap();
        let retained = BTreeMap::from([(name.to_owned(), selected)]);
        let output = tmp.path().join("output");
        prepare_packages(&roots, &output, &[package], &Default::default(), Some(tmp.path()),
            &retained, &mut None, &mut Default::default()).await.unwrap();
        let bytes = fs::read(output.join(format!("pkg/{name}/{version}.json"))).unwrap();
        let result: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(result["identity"], receipt["identity"]);
        assert!(result.get("installDirectory").is_none());
    }

    #[test]
    fn missing_graph_entries_only_exclude_affected_batch_roots() {
        use serde_json::json;
        let mut identities = BTreeMap::new();
        for (name, dependencies) in [
            ("healthy", vec!["common"]), ("common", vec![]), ("orphan", vec![]),
            ("first", vec!["shared", "orphan"]), ("second", vec!["shared", "common"]),
        ] {
            let identity: Identity = serde_json::from_value(json!({
                "recipe":"full-bottle-v7", "name":name, "version":"1", "bottle_url":"https://example.org",
                "bottle_digest":"a".repeat(64), "bottle_tag":"all", "metadata_digest":"b".repeat(64),
                "dependencies":dependencies.iter().map(|d| json!({"name":d})).collect::<Vec<_>>(),
                "preparation_digest":"c".repeat(64), "keg_only":false
            })).unwrap();
            identities.insert(name.to_owned(), identity);
        }
        let tmp = tempfile::tempdir().unwrap();
        let plan = tmp.path().join("plan.json");
        let roots = ["first", "absent", "second", "healthy"].map(String::from);
        let failures = BTreeMap::new();
        assert!(write_plan(tmp.path(), &roots, &identities, &failures, false).is_err());
        assert!(write_plan(tmp.path(), &roots[..3], &identities, &failures, true).is_err());
        assert!(!plan.exists());
        write_plan(tmp.path(), &roots, &identities, &failures, true).unwrap();
        let result: serde_json::Value = serde_json::from_slice(&fs::read(plan).unwrap()).unwrap();
        assert_eq!(result["requested"], json!(roots));
        assert_eq!(result["generations"], json!({"healthy":"1", "common":"1"}));
        let skipped = result["skipped"].as_object().unwrap();
        assert_eq!(skipped.len(), 3);
        for (root, missing) in [("first", "shared"), ("second", "shared"), ("absent", "absent")] {
            assert!(skipped[root].as_str().unwrap().contains(missing));
        }
    }

    #[tokio::test]
    async fn matching_installed_bottles_complete_without_downloading_or_staging() {
        use serde_json::json;
        let tmp = tempfile::tempdir().unwrap();
        let store = tmp.path().join("installed");
        let output = tmp.path().join("output");
        let digest = "a".repeat(64);
        let mut packages = Vec::new();
        for (name, deps) in [("dep", vec![]), ("app", vec!["dep"])] {
            let url = format!("https://ghcr.io/v2/homebrew/core/{name}/blobs/sha256:{digest}");
            let mut metadata = json!({"name": name, "tap":"homebrew/core", "versions":{"stable":"1"},
                "dependencies": deps, "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation",
                "sha256":digest, "url":url}}}}});
            if name == "dep" {
                metadata["post_install_steps"] = json!([{"type":"mkdir","path":{"path":"{{etc}}/dep"}}]);
            }
            let identity = json!({"recipe":"full-bottle-v7", "name":name, "version":"1", "bottle_url":url,
                "bottle_digest":digest, "bottle_tag":"all", "metadata_digest":"b".repeat(64),
                "dependencies":deps.iter().map(|d| json!({"name":d})).collect::<Vec<_>>(),
                "preparation_digest":digest, "keg_only":false});
            let dir = store.join(name).join("1");
            fs::create_dir_all(&dir).unwrap();
            let receipt = json!({"format":1, "identity":identity.to_string(), "entries":[]});
            fs::write(dir.join(".irnbru-receipt.json"), receipt.to_string()).unwrap();
            let mut mismatch: Identity = serde_json::from_value(identity).unwrap();
            mismatch.metadata_digest = "d".repeat(64);
            assert!(reusable_manifest(&dir, &mismatch, true).unwrap().is_none());
            let approved = reusable_manifest(&dir, &mismatch, false).unwrap().unwrap();
            let updated: Manifest = serde_json::from_slice(&approved).unwrap();
            let updated: Identity = serde_json::from_str(&updated.identity).unwrap();
            assert_eq!(updated.metadata_digest, mismatch.metadata_digest);
            mismatch.preparation_digest = Some("e".repeat(64));
            assert!(reusable_manifest(&dir, &mismatch, false).unwrap().is_none());
            mismatch.preparation_digest = Some(digest.clone());
            mismatch.bottle_digest = "c".repeat(64);
            assert!(reusable_manifest(&dir, &mismatch, false).unwrap().is_none());
            packages.push(crate::catalog::Package { formula: serde_json::from_value(metadata.clone()).unwrap(),
                metadata, reviewed_core_pin: false, source: PackageSource::Homebrew });
        }
        let roots = vec!["app".to_owned()];
        let versions = BTreeMap::from([("app".into(), "1".into()), ("dep".into(), "1".into())]);
        assert!(installed_dependency(&store, &roots, &versions, &packages[1]).unwrap().is_some());
        // Reinstall the root twice after catalog-only churn. A hook normally
        // requires matching metadata, so both passes must retain the active receipt.
        assert!(!packages[0].formula.post_install_steps.is_empty());
        packages[0].metadata["desc"] = json!("New description");
        for pass in 1..=2 {
            let retry = tmp.path().join(format!("retry-{pass}"));
            let selected = installed_dependency(&store, &roots, &versions, &packages[0]).unwrap().unwrap();
            let retained = BTreeMap::from([("dep".into(), selected)]);
            prepare_packages(&roots, &retry, &packages, &Default::default(), Some(&store),
                &retained, &mut None, &mut Default::default()).await.unwrap();
            assert!(!retry.join("pkg/dep/1").exists());
            assert_eq!(fs::read(retry.join("pkg/dep/1.json")).unwrap(),
                       fs::read(store.join("dep/1/.irnbru-receipt.json")).unwrap());
        }
        // Two independent failures surrounding a viable root must not discard
        // its prepared closure. An unrelated dependency must not be published.
        let mut broken = packages[1].clone();
        broken.formula.name = "broken".into();
        broken.formula.dependencies = vec!["absent".into()];
        let mut other = broken.clone();
        other.formula.name = "other".into();
        let mut orphan = packages[1].clone();
        orphan.formula.name = "orphan".into();
        let mut orphan_id: Identity = serde_json::from_str(&serde_json::from_slice::<Manifest>(
            &fs::read(store.join("app/1/.irnbru-receipt.json")).unwrap()).unwrap().identity).unwrap();
        orphan_id.name = "orphan".into();
        fs::create_dir_all(store.join("orphan/1")).unwrap();
        fs::write(store.join("orphan/1/.irnbru-receipt.json"), json!({"format":1,
            "identity":serde_json::to_string(&orphan_id).unwrap(),"entries":[]}).to_string()).unwrap();
        for name in ["broken", "other"] { fs::create_dir_all(store.join(name)).unwrap(); }
        other.formula.dependencies = vec!["orphan".into(), "broken".into()];
        let group = [orphan, broken, packages[0].clone(), packages[1].clone(), other];
        let selected = installed_dependency(&store, &roots, &versions, &packages[0]).unwrap().unwrap();
        let retained = BTreeMap::from([("dep".into(), selected), ("orphan".into(), (orphan_id, "1".into()))]);
        let mut commands = crate::tap::homebrew::Jobs::default();
        commands.batch = true;
        let partial = tmp.path().join("partial");
        let requested = ["broken".to_owned(), "app".to_owned(), "other".to_owned()];
        prepare_packages(&requested, &partial, &group, &Default::default(), Some(&store),
            &retained, &mut None, &mut commands).await.unwrap();
        let result: serde_json::Value = serde_json::from_slice(&fs::read(partial.join("plan.json")).unwrap()).unwrap();
        assert_eq!(result["generations"], json!({"dep":"1", "app":"1"}));
        assert_eq!(result["skipped"].as_object().unwrap().len(), 2);
        assert!(result["skipped"]["broken"].is_string() && result["skipped"]["other"].is_string());
        assert!(prepare_packages(&requested, &tmp.path().join("ordinary"), &group, &Default::default(),
            Some(&store), &retained, &mut None, &mut Default::default()).await.is_err());

        let mut republished = packages[0].metadata.clone();
        republished["bottle"]["stable"]["files"]["all"]["sha256"] = "c".repeat(64).into();
        republished["bottle"]["stable"]["files"]["all"]["url"] =
            format!("https://ghcr.io/v2/homebrew/core/dep/blobs/sha256:{}", "c".repeat(64)).into();
        // OpenSSL derives its certificate setup from another package. Resolving a
        // dependent must retain those installed results even if inputs changed.
        republished["post_install_steps"] = json!([{"type":"symlink","force":true,
            "source":{"path":"{{etc}}/ca-certificates/cert.pem"},"target":{"path":"{{pkgetc}}/cert.pem"}}]);
        packages[0].formula = serde_json::from_value(republished.clone()).unwrap();
        packages[0].metadata = republished;
        validate_package(&mut packages[0]).unwrap();
        assert!(!packages[0].formula.post_install_steps.is_empty());
        let older = BTreeMap::from([("dep".into(), "0.9".into())]);
        assert!(installed_dependency(&store, &roots, &older, &packages[0]).unwrap().is_none());
        assert!(installed_dependency(&store, &["dep".into()], &versions, &packages[0]).unwrap().is_none());
        let selected = installed_dependency(&store, &roots, &versions, &packages[0]).unwrap().unwrap();
        assert_eq!(selected.0.bottle_digest, digest);
        let retained = BTreeMap::from([("dep".into(), selected)]);
        prepare_packages(&roots, &output, &packages, &Default::default(), Some(&store), &retained, &mut None, &mut Default::default()).await.unwrap();
        let plan: serde_json::Value = serde_json::from_slice(&fs::read(output.join("plan.json")).unwrap()).unwrap();
        assert_eq!(plan["generations"], json!({"dep":"1", "app":"1"}));
        for package in packages {
            let rack = output.join("pkg").join(package.formula.name);
            assert!(!rack.join("1").exists());
            let manifest: Manifest = serde_json::from_slice(&fs::read(rack.join("1.json")).unwrap()).unwrap();
            let id: Identity = serde_json::from_str(&manifest.identity).unwrap();
            if id.name == "dep" {
                assert_eq!(fs::read(rack.join("1.json")).unwrap(), fs::read(store.join("dep/1/.irnbru-receipt.json")).unwrap());
                assert_eq!(id.metadata_digest, "b".repeat(64));
                assert_eq!(id.bottle_digest, digest);
            } else {
                assert_eq!(id.metadata_digest, hash(&serde_json::to_vec(&package.metadata).unwrap()));
            }
        }
    }

    #[test]
    fn bottle_defaults_preserve_etc_and_stage_var_examples() {
        let root = tempfile::tempdir().unwrap();
        fs::create_dir_all(root.path().join(".bottle/etc/tool")).unwrap();
        fs::create_dir_all(root.path().join(".bottle/var/run/tool")).unwrap();
        fs::write(root.path().join(".bottle/etc/tool/config"), "defaults").unwrap();
        stage_defaults(root.path()).unwrap();
        normalize_examples(root.path()).unwrap();
        assert_eq!(
            fs::read_to_string(root.path().join("etc/tool/config")).unwrap(),
            "defaults"
        );
        assert!(root.path().join("var.example/run/tool").is_dir());
        assert!(!root.path().join(".bottle/etc").exists());
        assert!(root.path().join("etc").is_dir());
    }
    #[test]
    fn examples_reject_conflicts_and_redirected_roots() {
        for conflicting in ["var.example", ".bottle/var"] {
            let root = tempfile::tempdir().unwrap();
            fs::create_dir_all(root.path().join("var")).unwrap();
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
        assert!(prepare(&["gh".into()], &output, &mut Default::default()).await.is_err());
        assert!(!output.exists());
    }
}
