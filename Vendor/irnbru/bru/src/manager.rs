use crate::{
    catalog::{self, Package},
    identity, policy,
    sandbox::HookSandbox,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File};
use std::io::Write;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Record {
    pub version: String,
    pub sha256: String,
    pub metadata: Value,
    pub links: BTreeMap<PathBuf, PathBuf>,
    #[serde(default = "default_linked")]
    pub linked: bool,
    #[serde(default)]
    pub explicit: Option<bool>,
}
impl Record {
    pub fn outdated(&self, latest: &Package) -> bool {
        let order =
            crate::version::compare_packages(&latest.formula.effective_version(), &self.version);
        let installed_scheme = self.metadata["version_scheme"].as_u64().unwrap_or(0);
        let latest_scheme = latest.metadata["version_scheme"].as_u64().unwrap_or(0);
        (latest_scheme > installed_scheme && !order.is_eq())
            || (latest_scheme == installed_scheme && order.is_gt())
    }
}

fn default_linked() -> bool {
    true
}

pub type State = BTreeMap<String, Record>;
#[derive(Serialize, Deserialize)]
struct Journal {
    before: State,
    after: State,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum InstallMode {
    Install,
    Upgrade,
    Exec,
    Reinstall,
}

#[derive(Serialize, Deserialize)]
struct ReinstallJournal {
    name: String,
    before: Record,
    version: String,
    had_keg: bool,
    completed: bool,
}

pub struct Manager {
    pub prefix: PathBuf,
    pub state: State,
    _lock: File,
    pub progress: crate::progress::Progress,
    pub downloader: zb_io::network::download::StreamingDownloader,
}

// Staging is independent of installed state and cannot activate a package.
struct Staged {
    package: Package,
    bottle: zb_core::SelectedBottle,
    temp: tempfile::TempDir,
    source: PathBuf,
}
impl Staged {
    fn new(
        prefix: &Path,
        package: Package,
        bottle: zb_core::SelectedBottle,
        temp: tempfile::TempDir,
    ) -> Result<Self> {
        let name = &package.formula.name;
        let version = package.formula.effective_version();
        catalog::component(&version)?;
        let source = temp.path().join(name).join(&version);
        if source.canonicalize()? != source
            || !source.is_dir()
            || fs::symlink_metadata(&source)?.file_type().is_symlink()
        {
            return Err("bottle lacks its expected package/version directory".into());
        }
        sanitize_tree(&source)?;
        #[cfg(target_os = "macos")]
        zb_io::extraction::patch::relocate_keg(
            &source,
            &prefix.join("pkg"),
            name,
            &version,
            bottle.build_prefix(),
        )?;
        Ok(Self {
            package,
            bottle,
            temp,
            source,
        })
    }
}

impl Manager {
    pub fn open(prefix: &Path) -> Result<Self> {
        let progress = crate::progress::Progress::start("checking installed packages…");
        fs::create_dir_all(prefix.join(".state"))?;
        let lock =
            crate::locking::exclusive_with_wait(&prefix.join(".state/install.lock"), || {
                progress.phase("waiting for another bru operation…".into())
            })?;
        let state = read_state(prefix)?;
        let mut manager = Self {
            prefix: prefix.to_owned(),
            state,
            _lock: lock,
            progress,
            downloader: Default::default(),
        };
        let journal = prefix.join(".state/transaction.json");
        if journal.exists() {
            let pending: Journal = serde_json::from_slice(&fs::read(&journal)?)?;
            manager.switch_links(&pending.after, &pending.before)?;
            atomic_json(&prefix.join(".state/packages.json"), &pending.before)?;
            manager.state = read_state(prefix)?;
            remove_durable(&journal)?;
        }
        manager.recover_reinstall()?;
        manager.recover_preparing()?;
        manager.cleanup_staging()?;
        manager.cleanup_legacy_downloads()?;
        Ok(manager)
    }

    fn cleanup_legacy_downloads(&self) -> Result<()> {
        let entries = match fs::read_dir(self.prefix.join("var/cache/bru/blobs")) {
            Ok(entries) => entries,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e.into()),
        };
        for entry in entries {
            let entry = entry?;
            if entry.file_type()?.is_file() {
                fs::remove_file(entry.path())?;
            }
        }
        Ok(())
    }

    // The install lock also covers surviving helper processes from a killed parent.
    fn cleanup_staging(&self) -> Result<()> {
        for (directory, prefix) in [("tmp", "pour-"), (".state", "link-")] {
            let entries = match fs::read_dir(self.prefix.join(directory)) {
                Ok(entries) => entries,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.into()),
            };
            for entry in entries {
                let entry = entry?;
                if entry.file_name().to_string_lossy().starts_with(prefix) {
                    if entry.file_type()?.is_dir() {
                        fs::remove_dir_all(entry.path())?;
                    } else {
                        fs::remove_file(entry.path())?;
                    }
                }
            }
        }
        Ok(())
    }

    fn recover_preparing(&self) -> Result<()> {
        let marker = self.prefix.join(".state/preparing.json");
        let bytes = match fs::read(&marker) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e.into()),
        };
        let (name, version): (String, String) = serde_json::from_slice(&bytes)?;
        catalog::component(&name)?;
        catalog::component(&version)?;
        let rack = self.prefix.join("pkg").join(&name);
        safe_parent(&self.prefix, &rack)?;
        if self.state.get(&name).is_none_or(|r| r.version != version) {
            let keg = rack.join(version);
            match fs::symlink_metadata(&keg) {
                Ok(md) if md.is_dir() => fs::remove_dir_all(keg)?,
                Ok(_) => fs::remove_file(keg)?,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
                Err(e) => return Err(e.into()),
            }
        }
        remove_durable(&marker)?;
        Ok(())
    }

    pub async fn install(
        &mut self,
        packages: Vec<Package>,
        upgrade: bool,
        held: &BTreeSet<String>,
        requested: &[String],
    ) -> Result<()> {
        self.install_with_approval(packages, upgrade, held, requested, |_| Ok(()))
            .await
    }

    pub async fn install_with_approval(
        &mut self,
        packages: Vec<Package>,
        upgrade: bool,
        held: &BTreeSet<String>,
        requested: &[String],
        approve: impl FnOnce(&Self) -> Result<()>,
    ) -> Result<()> {
        self.install_mode(
            packages,
            if upgrade {
                InstallMode::Upgrade
            } else {
                InstallMode::Install
            },
            held,
            requested,
            approve,
        )
        .await
    }

    pub async fn install_for_exec(&mut self, packages: Vec<Package>) -> Result<()> {
        self.install_mode(packages, InstallMode::Exec, &BTreeSet::new(), &[], |_| {
            Ok(())
        })
        .await
    }

    pub async fn reinstall_with_approval(
        &mut self,
        packages: Vec<Package>,
        held: &BTreeSet<String>,
        requested: &[String],
        approve: impl FnOnce(&Self) -> Result<()>,
    ) -> Result<()> {
        self.install_mode(packages, InstallMode::Reinstall, held, requested, approve)
            .await
    }

    async fn install_mode(
        &mut self,
        packages: Vec<Package>,
        mode: InstallMode,
        held: &BTreeSet<String>,
        requested: &[String],
        approve: impl FnOnce(&Self) -> Result<()>,
    ) -> Result<()> {
        crate::cancel::check()?;
        let _inherited_lock = crate::locking::inherit(&self._lock)?;
        self.downloader.set_cancellation(crate::cancel::requested);
        let progress = self.progress.clone();
        let result = {
            let work = self.install_mode_inner(packages, mode, held, requested, approve);
            tokio::pin!(work);
            tokio::select! {
                result = &mut work => result,
                _ = crate::cancel::cancelled() => {
                    progress.phase("cancelling; waiting for workers…".into());
                    work.await
                }
            }
        };
        if (result.is_err() || crate::cancel::requested())
            && !self.prefix.join(".state/transaction.json").exists()
        {
            self.recover_reinstall()?;
            self.recover_preparing()?;
        }
        crate::cancel::check()?;
        result
    }

    async fn install_mode_inner(
        &mut self,
        packages: Vec<Package>,
        mode: InstallMode,
        held: &BTreeSet<String>,
        requested: &[String],
        approve: impl FnOnce(&Self) -> Result<()>,
    ) -> Result<()> {
        let upgrade = matches!(mode, InstallMode::Upgrade | InstallMode::Reinstall);
        let publish = mode == InstallMode::Install;
        let dependencies: BTreeSet<_> = packages
            .iter()
            .flat_map(|p| p.formula.runtime_dependencies())
            .collect();
        let selected: BTreeSet<_> = packages
            .iter()
            .filter(|p| {
                requested.iter().any(|name| {
                    name == &p.formula.name
                        || p.formula.aliases.contains(name)
                        || p.formula.oldnames.contains(name)
                })
            })
            .map(|p| p.formula.name.clone())
            .collect();
        let reinstall = if mode == InstallMode::Reinstall {
            selected.clone()
        } else {
            BTreeSet::new()
        };
        let explicit: BTreeSet<_> = selected
            .into_iter()
            .filter(|name| mode != InstallMode::Reinstall || !self.state.contains_key(name))
            .collect();
        for name in &reinstall {
            if held.contains(name) {
                return Err(format!(
                    "{name} is required by a managed service; stop it before reinstalling"
                )
                .into());
            }
        }
        let mut published = BTreeSet::new();
        let mut pending: Vec<_> = packages
            .iter()
            .filter(|p| {
                publish
                    || (upgrade
                        && self
                            .state
                            .get(&p.formula.name)
                            .map_or(!dependencies.contains(&p.formula.name), |r| r.linked))
            })
            .map(|p| p.formula.name.clone())
            .collect();
        while let Some(name) = pending.pop() {
            if published.insert(name.clone())
                && let Some(package) = packages.iter().find(|p| p.formula.name == name)
            {
                pending.extend(package.formula.runtime_dependencies());
            }
        }
        let mut pending = Vec::new();
        let mut after = self.state.clone();
        let mut records_changed = false;
        for package in packages {
            let name = &package.formula.name;
            let bottle = policy::core_bottle(&package.formula)?;
            if let Some(old) = self.state.get(name) {
                if !reinstall.contains(name) && !old.outdated(&package) {
                    if (published.contains(name) && !old.linked)
                        || (explicit.contains(name) && old.explicit != Some(true))
                    {
                        let record = after.get_mut(name).unwrap();
                        if published.contains(name) && !record.linked {
                            record.links = package_links(
                                &self.prefix,
                                &self.prefix.join("pkg").join(name).join(&record.version),
                                &catalog::parse(&serde_json::to_vec(&old.metadata)?)?,
                            )?;
                            record.linked = true;
                        }
                        record.explicit =
                            Some(record.explicit == Some(true) || explicit.contains(name));
                        records_changed = true;
                    }
                    continue;
                }
                if !upgrade && !(mode == InstallMode::Install && dependencies.contains(name)) {
                    return Err(format!("{name}: a newer package version is available; run bru upgrade {name} before installing this dependency closure").into());
                }
                if held.contains(name) {
                    if mode == InstallMode::Install {
                        return Err(format!("{name}: upgrade required but held by a managed service; stop that service before installing").into());
                    }
                    self.progress.message(format!(
                        "{name}: service update pending; use bru services upgrade NAME"
                    ));
                    continue;
                }
            }
            // Never advance a dependent against dependencies intentionally held back.
            if package
                .formula
                .runtime_dependencies()
                .iter()
                .any(|dep| held.contains(dep))
                && (upgrade || mode == InstallMode::Install)
            {
                if mode == InstallMode::Install {
                    return Err(format!("{name}: a dependency is held by a managed service; stop that service before installing").into());
                }
                if reinstall.contains(name) {
                    return Err(format!("{name}: a dependency is held by a managed service; stop that service before reinstalling").into());
                }
                self.progress
                    .message(format!("{name}: held back by a managed service dependency"));
                continue;
            }
            let linked = published.contains(name) || self.state.get(name).is_some_and(|r| r.linked);
            pending.push((package, bottle, linked));
        }
        if pending.is_empty() && !records_changed {
            return Ok(());
        }
        crate::cancel::check()?;
        approve(self)?;
        crate::cancel::check()?;
        if records_changed {
            self.commit(after)?;
        }
        if pending.is_empty() {
            return Ok(());
        }

        let progress = self.progress.clone();
        progress.phase("connecting to download server…".into());
        use futures::{StreamExt, stream};
        let urls = pending
            .iter()
            .map(|(_, b, _)| b.url.clone())
            .collect::<Vec<_>>();
        let _ = crate::cancel::until(tokio::time::timeout(
            std::time::Duration::from_secs(2),
            self.downloader.prefetch_tokens(&urls),
        ))
        .await?;
        progress.downloads(pending.iter().map(|(p, _, _)| p.formula.name.clone()));
        let probes = pending
            .iter()
            .map(|(p, b, _)| (p.formula.name.clone(), b.url.clone(), b.sha256.clone()))
            .collect::<Vec<_>>();
        let downloader = self.downloader.clone();
        let size_downloader = &downloader;
        let sizes = async {
            let mut requests = stream::iter(probes.iter().map(|(name, url, sha)| async move {
                (name, size_downloader.size(url, sha).await)
            }))
            .buffer_unordered(16);
            let _ = tokio::time::timeout(std::time::Duration::from_secs(5), async {
                while let Some((name, size)) = requests.next().await {
                    if let Some(size) = size {
                        progress.download_size(name, size);
                    }
                }
            })
            .await;
        };
        // The downloader limits HTTP transfers; local preparation holds no slot.
        // Only private staging directories are written by background workers.
        let prefix = self.prefix.clone();
        let jobs = pending.into_iter().map(|(package, bottle, linked)| {
            let downloader = &downloader;
            let progress = progress.clone();
            let prefix = prefix.clone();
            async move {
                crate::cancel::check().map_err(|e| e.to_string())?;
                let name = package.formula.name.clone();
                let callback = progress.clone();
                let temp = downloader
                    .extract(
                        &bottle.url,
                        &bottle.sha256,
                        &name,
                        std::sync::Arc::new(move |event| callback.event(event)),
                        &prefix.join("tmp"),
                    )
                    .await
                    .map_err(|e| e.to_string())?;
                crate::cancel::check().map_err(|e| e.to_string())?;
                let staged = tokio::task::spawn_blocking(move || {
                    crate::cancel::check().map_err(|e| e.to_string())?;
                    Staged::new(&prefix, package, bottle, temp).map_err(|e| e.to_string())
                })
                .await
                .map_err(|e| e.to_string())??;
                Ok::<_, String>((staged, linked))
            }
        });
        let (sender, mut receiver) = tokio::sync::mpsc::unbounded_channel();
        let preparation = async move {
            // Poll all preparation jobs concurrently, yielding in dependency order.
            let mut jobs = jobs.collect::<stream::FuturesOrdered<_>>();
            while let Some(result) = jobs.next().await {
                // Keep draining after an activation failure so no worker outlives the lock.
                let _ = sender.send(result);
            }
        };
        let preparation = async {
            tokio::pin!(preparation);
            tokio::select! {
                _ = &mut preparation => {},
                _ = sizes => preparation.await,
            }
        };
        let activation = async {
            while let Some(result) = receiver.recv().await {
                let (staged, linked) = result?;
                crate::cancel::check()?;
                // Hooks and filesystem commits must not block network polling, including
                // callers using a single-threaded runtime. The worker shares our held lock.
                let mut worker = Manager {
                    prefix: self.prefix.clone(),
                    state: self.state.clone(),
                    _lock: self._lock.try_clone()?,
                    progress: progress.clone(),
                    downloader: downloader.clone(),
                };
                let explicit = explicit.contains(&staged.package.formula.name);
                let reinstall = reinstall.contains(&staged.package.formula.name);
                let (state, result) = tokio::task::spawn_blocking(move || {
                    let result = if reinstall {
                        worker.activate_reinstall(staged, linked, explicit)
                    } else {
                        worker.activate(staged, linked, explicit)
                    }
                    .map_err(|e| e.to_string());
                    (worker.state, result)
                })
                .await?;
                self.state = state;
                result?;
            }
            Ok::<_, Box<dyn std::error::Error>>(())
        };
        let (_, result) = tokio::join!(preparation, activation);
        result
    }

    fn activate_reinstall(&mut self, staged: Staged, linked: bool, explicit: bool) -> Result<()> {
        let name = &staged.package.formula.name;
        let Some(before) = self.state.get(name).cloned() else {
            return self.activate(staged, linked, explicit);
        };
        crate::cancel::check()?;
        catalog::component(&before.version)?;
        let rack = self.prefix.join("pkg").join(name);
        safe_parent(&self.prefix, &rack)?;
        let keg = rack.join(&before.version);
        let backup = rack.join(format!("{}.reinstall", before.version));
        if backup.exists() || backup == rack.join(staged.package.formula.effective_version()) {
            return Err(format!("{}: reinstall backup path is occupied", backup.display()).into());
        }
        let mut journal = ReinstallJournal {
            name: name.clone(),
            before,
            version: staged.package.formula.effective_version(),
            had_keg: keg.exists(),
            completed: false,
        };
        let marker = self.prefix.join(".state/reinstall.json");
        atomic_json(&marker, &journal)?;
        let result = (|| {
            let mut unlinked = self.state.clone();
            unlinked.remove(&journal.name);
            self.switch_links(&self.state, &unlinked)?;
            if journal.had_keg {
                fs::rename(&keg, &backup)?;
                File::open(&rack)?.sync_all()?;
            }
            self.state = unlinked;
            self.activate(
                staged,
                linked,
                explicit || journal.before.explicit == Some(true),
            )?;
            journal.completed = true;
            atomic_json(&marker, &journal)?;
            Ok(())
        })();
        // A surviving link transaction must be recovered first by Manager::open.
        if !self.prefix.join(".state/transaction.json").exists() {
            self.recover_reinstall()?;
        }
        result
    }

    fn recover_reinstall(&mut self) -> Result<()> {
        let marker = self.prefix.join(".state/reinstall.json");
        let bytes = match fs::read(&marker) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e.into()),
        };
        let journal: ReinstallJournal = serde_json::from_slice(&bytes)?;
        catalog::component(&journal.name)?;
        catalog::component(&journal.before.version)?;
        catalog::component(&journal.version)?;
        let rack = self.prefix.join("pkg").join(&journal.name);
        safe_parent(&self.prefix, &rack)?;
        let keg = rack.join(&journal.before.version);
        let backup = rack.join(format!("{}.reinstall", journal.before.version));
        if journal.completed {
            if backup.exists() {
                fs::remove_dir_all(&backup)?;
            }
        } else {
            let replacement = rack.join(&journal.version);
            if (backup.exists() || !journal.had_keg || journal.version != journal.before.version)
                && replacement.exists()
            {
                fs::remove_dir_all(replacement)?;
            }
            if backup.exists() {
                fs::rename(&backup, &keg)?;
            }
            File::open(&rack)?.sync_all()?;
            let mut restored = self.state.clone();
            restored.insert(journal.name, journal.before);
            self.switch_links(&self.state, &restored)?;
            atomic_json(&self.prefix.join(".state/packages.json"), &restored)?;
            self.state = restored;
        }
        File::open(&rack)?.sync_all()?;
        remove_durable(&marker)?;
        Ok(())
    }

    fn activate(&mut self, staged: Staged, linked: bool, explicit: bool) -> Result<()> {
        crate::cancel::check()?;
        let progress = self.progress.clone();
        let name = staged.package.formula.name.clone();
        progress.activating(&name);
        let mut record = self.prepare(staged, &progress)?;
        record.linked = linked;
        record.explicit = Some(
            explicit
                || self
                    .state
                    .get(&name)
                    .is_some_and(|r| r.explicit == Some(true)),
        );
        if !linked {
            record
                .links
                .retain(|path, _| path.starts_with(self.prefix.join("opt")));
        }
        let keg = self.prefix.join("pkg").join(&name).join(&record.version);
        let mut after = self.state.clone();
        after.insert(name.clone(), record);
        self.commit(after)?;
        remove_durable(&self.prefix.join(".state/preparing.json"))?;
        progress.installed(&keg);
        Ok(())
    }

    fn prepare(&self, staged: Staged, progress: &crate::progress::Progress) -> Result<Record> {
        let Staged {
            package,
            bottle,
            temp,
            source,
        } = staged;
        let name = &package.formula.name;
        let version = package.formula.effective_version();
        catalog::component(&version)?;
        let rack = self.prefix.join("pkg").join(name);
        fs::create_dir_all(&rack)?;
        let keg = rack.join(&version);
        if keg.exists() {
            if self.state.get(name).is_some_and(|r| r.version == version) {
                return Err("refusing to overwrite an active keg".into());
            }
            fs::remove_dir_all(&keg)?;
        }
        atomic_json(
            &self.prefix.join(".state/preparing.json"),
            &(name, &version),
        )?;
        fs::rename(&source, &keg)?;
        let prepared = (|| -> Result<Record> {
            self.run_hooks(&package, &keg, temp.path(), progress)?;
            // Hooks may create files with surprising modes. Never publish those.
            sanitize_tree(&keg)?;
            let links = package_links(&self.prefix, &keg, &package)?;
            Ok(Record {
                version: version.clone(),
                sha256: bottle.sha256.clone(),
                metadata: package.metadata.clone(),
                links,
                linked: true,
                explicit: Some(false),
            })
        })();
        if prepared.is_err() {
            fs::remove_dir_all(&keg)?;
        }
        prepared
    }

    fn run_hooks(
        &self,
        package: &Package,
        keg: &Path,
        scratch: &Path,
        progress: &crate::progress::Progress,
    ) -> Result<()> {
        // This entrypoint accepts only packages resolved from the official core
        // API; a third-party formula cannot opt in by setting a worker argument.
        if package.metadata["tap"] != "homebrew/core" {
            return Err("third-party hooks are unsupported".into());
        }
        let steps = crate::hooks::package_steps(package, keg)?;
        if steps.as_array().is_none_or(Vec::is_empty) {
            return Ok(());
        }
        let request = scratch.join("request.json");
        atomic_json(
            &request,
            &json!({ "prefix": self.prefix, "name": package.formula.name,
            "version": package.formula.effective_version(), "stable": package.formula.versions.stable,
            "scratch": scratch, "steps": steps, "official_core": true }),
        )?;
        let sandbox = HookSandbox::for_official_core(&self.prefix, keg, scratch)?;
        // The non-setuid worker enters the sandbox itself before dispatching any
        // operations. Launching it under sandbox-exec would prevent loader setup.
        let worker = self.prefix.join("libexec/bru-worker");
        let mut command = identity::clean_command(worker.to_str().ok_or("invalid worker path")?);
        command
            .arg(&request)
            .current_dir(keg)
            .env("HOME", scratch)
            .env("TMPDIR", scratch)
            .env("XDG_CACHE_HOME", scratch);
        let (uid, gid) = unsafe { (libc::geteuid(), libc::getegid()) };
        identity::child_identity(&mut command, uid, gid);
        let _ = sandbox; // Validate all roots before spawning.
        let output = crate::cancel::output(&mut command)?;
        if !output.stdout.is_empty() {
            progress.message(
                String::from_utf8_lossy(&output.stdout)
                    .trim_end()
                    .to_owned(),
            );
        }
        if !output.status.success() {
            return Err(format!(
                "{}: post-install failed; previous version remains active\n{}",
                package.formula.name,
                String::from_utf8_lossy(&output.stderr)
            )
            .into());
        }
        Ok(())
    }

    pub fn uninstall(&mut self, name: &str, held: &BTreeSet<String>) -> Result<()> {
        policy::core_name(name)?;
        if held.contains(name) {
            return Err(format!("{name} is required by a managed service; stop it first").into());
        }
        for (other, record) in &self.state {
            let package = catalog::parse(&serde_json::to_vec(&record.metadata)?)?;
            if other != name
                && package
                    .formula
                    .runtime_dependencies()
                    .contains(&name.to_string())
            {
                return Err(format!("{name} is required by installed package {other}").into());
            }
        }
        if !self.state.contains_key(name) {
            return Err(format!("{name} is not installed").into());
        }
        let mut after = self.state.clone();
        after.remove(name);
        self.commit(after)?;
        fs::remove_dir_all(self.prefix.join("pkg").join(name))?;
        self.progress
            .message(format!("Uninstalled {name}; user service data preserved"));
        Ok(())
    }

    pub fn commit(&mut self, after: State) -> Result<()> {
        // Once journaled, finish or roll back before observing cancellation again.
        crate::cancel::check()?;
        // Conflicts are checked before recording the transaction or changing links.
        let before_links = flatten(&self.state)?;
        for (path, target) in flatten(&after)? {
            match fs::symlink_metadata(&path) {
                Ok(md) => {
                    let expected = before_links.get(&path).unwrap_or(&target);
                    if !md.file_type().is_symlink() || fs::read_link(&path)? != *expected {
                        return Err(format!(
                            "link conflict: {} (existing command preserved)",
                            path.display()
                        )
                        .into());
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
                Err(e) => return Err(e.into()),
            }
        }
        let journal_path = self.prefix.join(".state/transaction.json");
        atomic_json(
            &journal_path,
            &Journal {
                before: self.state.clone(),
                after: after.clone(),
            },
        )?;
        let result = self
            .switch_links(&self.state, &after)
            .and_then(|_| atomic_json(&self.prefix.join(".state/packages.json"), &after));
        if let Err(e) = result {
            self.switch_links(&after, &self.state)?;
            atomic_json(&self.prefix.join(".state/packages.json"), &self.state)?;
            remove_durable(&journal_path)?;
            return Err(e);
        }
        self.state = after;
        remove_durable(&journal_path)?;
        Ok(())
    }

    fn switch_links(&self, before: &State, after: &State) -> Result<()> {
        let old = flatten(before)?;
        let new = flatten(after)?;
        let mut changed_directories = BTreeSet::new();
        for (path, target) in &old {
            if !new.contains_key(path) && fs::read_link(path).ok().as_ref() == Some(target) {
                fs::remove_file(path)?;
                changed_directories.insert(path.parent().ok_or("missing link parent")?.to_owned());
            }
        }
        for (path, target) in new {
            if !path.starts_with(&self.prefix) || !target.starts_with(self.prefix.join("pkg")) {
                return Err("invalid stored link".into());
            }
            safe_parent(&self.prefix, path.parent().ok_or("missing link parent")?)?;
            if fs::read_link(&path).ok().as_ref() == Some(&target) {
                continue;
            }
            let temp = tempfile::Builder::new()
                .prefix("link-")
                .tempdir_in(self.prefix.join(".state"))?;
            let staged = temp.path().join("link");
            symlink(&target, &staged)?;
            fs::rename(staged, &path)?;
            changed_directories.insert(path.parent().ok_or("missing link parent")?.to_owned());
        }
        for directory in changed_directories {
            File::open(directory)?.sync_all()?;
        }
        Ok(())
    }
}

pub fn read_state(prefix: &Path) -> Result<State> {
    match fs::read(prefix.join(".state/packages.json")) {
        Ok(bytes) => {
            let mut state: State = serde_json::from_slice(&bytes)?;
            // Older state did not record install intent; infer linked graph roots once.
            let dependencies: BTreeSet<_> = state
                .values()
                .filter_map(|r| serde_json::from_value::<zb_core::Formula>(r.metadata.clone()).ok())
                .flat_map(|f| f.runtime_dependencies())
                .collect();
            for (name, record) in &mut state {
                record
                    .explicit
                    .get_or_insert(record.linked && !dependencies.contains(name));
            }
            Ok(state)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(State::new()),
        Err(e) => Err(e.into()),
    }
}

pub fn atomic_json(path: &Path, value: &impl Serialize) -> Result<()> {
    let parent = path.parent().ok_or("missing parent")?;
    let mut file = tempfile::NamedTempFile::new_in(parent)?;
    serde_json::to_writer_pretty(&mut file, value)?;
    file.write_all(b"\n")?;
    file.as_file().sync_all()?;
    file.persist(path)?;
    File::open(parent)?.sync_all()?;
    Ok(())
}

fn safe_parent(prefix: &Path, parent: &Path) -> Result<()> {
    let mut path = prefix.to_owned();
    for part in parent.strip_prefix(prefix)?.components() {
        if !matches!(part, std::path::Component::Normal(_)) {
            return Err("unsafe link parent".into());
        }
        path.push(part);
        match fs::symlink_metadata(&path) {
            Ok(md) if md.is_dir() => (),
            Ok(_) => {
                return Err(
                    format!("refusing to traverse link destination {}", path.display()).into(),
                );
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => fs::create_dir(&path)?,
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

fn flatten(state: &State) -> Result<BTreeMap<PathBuf, PathBuf>> {
    let mut links = BTreeMap::new();
    for record in state.values() {
        for (path, target) in &record.links {
            if links.insert(path.clone(), target.clone()).is_some() {
                return Err(format!("packages conflict at {}", path.display()).into());
            }
        }
    }
    Ok(links)
}

fn package_links(
    prefix: &Path,
    keg: &Path,
    package: &Package,
) -> Result<BTreeMap<PathBuf, PathBuf>> {
    let mut links = BTreeMap::new();
    for name in std::iter::once(&package.formula.name)
        .chain(package.formula.aliases.iter())
        .chain(package.formula.oldnames.iter())
    {
        policy::core_name(name)?;
        links.insert(prefix.join("opt").join(name), keg.to_owned());
    }
    // These reviewed hooks generate immutable configuration in their own keg.
    if matches!(
        package.formula.name.as_str(),
        "ca-certificates" | "openssl@3" | "openssl@4"
    ) {
        let relative = Path::new("etc")
            .join(&package.formula.name)
            .join("cert.pem");
        let source = keg.join(&relative);
        if !source.is_file() {
            return Err("certificate hook did not produce its bundle/link".into());
        }
        links.insert(prefix.join(relative), source);
    }
    if !package.formula.is_keg_only() {
        for dir in ["bin", "sbin", "lib", "include", "share"] {
            let source = keg.join(dir);
            if !source.exists() {
                continue;
            }
            if fs::symlink_metadata(&source)?.file_type().is_symlink() {
                return Err("top-level keg link directory is a symlink".into());
            }
            for entry in walkdir::WalkDir::new(&source).follow_links(false) {
                let entry = entry?;
                if entry.file_type().is_dir() {
                    continue;
                }
                let relative = entry.path().strip_prefix(keg)?;
                if ["bin/bru", "sbin/bru", "bin/brx", "sbin/brx"]
                    .iter()
                    .any(|p| relative == Path::new(p))
                {
                    return Err("package tries to replace bru".into());
                }
                links.insert(prefix.join(relative), entry.path().to_owned());
            }
        }
    }
    Ok(links)
}

fn sanitize_tree(root: &Path) -> Result<()> {
    for entry in walkdir::WalkDir::new(root).follow_links(false) {
        let entry = entry?;
        if entry.file_type().is_symlink() {
            continue;
        }
        if !entry.file_type().is_file() && !entry.file_type().is_dir() {
            return Err("bottle contains a special file".into());
        }
        let mode = entry.metadata()?.permissions().mode() & 0o755;
        fs::set_permissions(entry.path(), fs::Permissions::from_mode(mode))?;
    }
    Ok(())
}

fn remove_durable(path: &Path) -> Result<()> {
    fs::remove_file(path)?;
    File::open(path.parent().ok_or("missing parent")?)?.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn setup() -> (tempfile::TempDir, Manager) {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path().canonicalize().unwrap();
        for dir in ["pkg/jq/1/bin", "pkg/jq/2/bin", "tmp", "bin"] {
            fs::create_dir_all(prefix.join(dir)).unwrap();
        }
        let manager = Manager::open(&prefix).unwrap();
        (root, manager)
    }
    #[test]
    fn opening_manager_cleans_legacy_downloads_but_preserves_lookup_cache() {
        let (root, manager) = setup();
        let prefix = root.path().canonicalize().unwrap();
        drop(manager);
        let cache = prefix.join("var/cache/bru");
        fs::create_dir_all(cache.join("blobs/nested")).unwrap();
        fs::write(cache.join("blobs/old.tar.gz"), b"old bottle").unwrap();
        fs::write(cache.join("executables.txt"), b"jq").unwrap();
        let _manager = Manager::open(&prefix).unwrap();
        assert!(!cache.join("blobs/old.tar.gz").exists());
        assert!(cache.join("blobs/nested").is_dir());
        assert_eq!(fs::read(cache.join("executables.txt")).unwrap(), b"jq");
    }

    fn state(prefix: &Path, version: &str) -> State {
        let link = prefix.join("bin/jq");
        let target = prefix.join(format!("pkg/jq/{version}/bin/jq"));
        fs::write(&target, version).unwrap();
        BTreeMap::from([(
            "jq".into(),
            Record {
                linked: true,
                explicit: Some(false),
                version: version.into(),
                sha256: "a".repeat(64),
                metadata: json!({}),
                links: BTreeMap::from([(link, target)]),
            },
        )])
    }
    #[test]
    fn outdated_matches_homebrew_versions_revisions_and_schemes() {
        for (installed, revision, old_scheme, latest, new_revision, new_scheme, expected) in [
            ("1.0", 0, 0, "1.0", 0, 0, false),
            ("1.0", 0, 0, "1.0", 1, 0, true),
            ("1.0", 2, 0, "1.0", 1, 0, false),
            ("1.9", 0, 0, "1.10", 0, 0, true),
            ("2.0", 0, 0, "1.0", 0, 0, false),
            ("2.0", 0, 0, "1.0", 0, 1, true),
            ("1.0", 0, 1, "2.0", 0, 0, false),
            ("1.0", 0, 0, "1.0", 0, 1, false),
            ("1.0", 0, 0, "1.0.0", 0, 0, false),
            ("1.0rc1", 0, 0, "1.0", 0, 0, true),
        ] {
            let metadata = |version, revision, scheme| {
                json!({
                    "name":"fixture", "tap":"homebrew/core", "dependencies":[],
                    "versions":{"stable":version}, "revision":revision, "version_scheme":scheme,
                    "bottle":{"stable":{"files":{}}}
                })
            };
            let old = catalog::parse(
                &serde_json::to_vec(&metadata(installed, revision, old_scheme)).unwrap(),
            )
            .unwrap();
            let latest = catalog::parse(
                &serde_json::to_vec(&metadata(latest, new_revision, new_scheme)).unwrap(),
            )
            .unwrap();
            let record = Record {
                version: old.formula.effective_version(),
                metadata: old.metadata,
                sha256: "old".into(),
                links: Default::default(),
                linked: true,
                explicit: Some(true),
            };
            assert_eq!(
                record.outdated(&latest),
                expected,
                "{} -> {} (schemes {old_scheme} -> {new_scheme})",
                record.version,
                latest.formula.effective_version()
            );
        }
    }

    #[test]
    fn activation_and_interrupted_transaction_recover_previous_version() {
        let (_root, mut manager) = setup();
        let before = state(&manager.prefix, "1");
        manager.commit(before.clone()).unwrap();
        let after = state(&manager.prefix, "2");
        atomic_json(
            &manager.prefix.join(".state/transaction.json"),
            &Journal {
                before: before.clone(),
                after: after.clone(),
            },
        )
        .unwrap();
        manager.switch_links(&before, &after).unwrap();
        atomic_json(&manager.prefix.join(".state/packages.json"), &after).unwrap();
        let prefix = manager.prefix.clone();
        drop(manager);
        let manager = Manager::open(&prefix).unwrap();
        assert_eq!(manager.state["jq"].version, "1");
        assert_eq!(fs::read_to_string(prefix.join("bin/jq")).unwrap(), "1");
        assert!(!prefix.join(".state/transaction.json").exists());
    }
    #[test]
    fn interrupted_reinstall_recovers_at_each_mutation_boundary() {
        for version in ["1", "2"] {
            for phase in 0..=5 {
                let (_root, mut manager) = setup();
                let before = state(&manager.prefix, "1");
                manager.commit(before.clone()).unwrap();
                let rack = manager.prefix.join("pkg/jq");
                let marker = manager.prefix.join(".state/reinstall.json");
                let journal = ReinstallJournal {
                    name: "jq".into(),
                    before: before["jq"].clone(),
                    version: version.into(),
                    had_keg: true,
                    completed: phase == 5,
                };
                atomic_json(&marker, &journal).unwrap();
                if phase >= 1 {
                    manager.switch_links(&before, &State::new()).unwrap();
                }
                if phase >= 2 {
                    fs::rename(rack.join("1"), rack.join("1.reinstall")).unwrap();
                    fs::create_dir_all(rack.join(version).join("bin")).unwrap();
                    fs::write(rack.join(version).join("bin/jq"), "replacement").unwrap();
                    atomic_json(
                        &manager.prefix.join(".state/preparing.json"),
                        &("jq", version),
                    )
                    .unwrap();
                }
                if phase >= 3 {
                    let mut after = before.clone();
                    let record = after.get_mut("jq").unwrap();
                    record.version = version.into();
                    record.sha256 = "b".repeat(64);
                    record.links.insert(
                        manager.prefix.join("bin/jq"),
                        rack.join(version).join("bin/jq"),
                    );
                    manager.switch_links(&State::new(), &after).unwrap();
                    atomic_json(&manager.prefix.join(".state/packages.json"), &after).unwrap();
                    if phase == 4 {
                        atomic_json(
                            &manager.prefix.join(".state/transaction.json"),
                            &Journal {
                                before: State::new(),
                                after,
                            },
                        )
                        .unwrap();
                    }
                }
                let prefix = manager.prefix.clone();
                drop(manager);
                let recovered = Manager::open(&prefix).unwrap();
                assert_eq!(
                    fs::read_to_string(prefix.join("bin/jq")).unwrap(),
                    if phase == 5 { "replacement" } else { "1" },
                    "version {version}, phase {phase}"
                );
                assert_eq!(
                    recovered.state["jq"].sha256,
                    if phase == 5 { "b" } else { "a" }.repeat(64)
                );
                assert!(!marker.exists());
                assert!(!rack.join("1.reinstall").exists());
                assert!(!prefix.join(".state/preparing.json").exists());
            }
        }
    }

    #[test]
    fn conflicts_and_symlink_parents_preserve_existing_files() {
        let (root, mut manager) = setup();
        fs::write(manager.prefix.join("bin/jq"), "existing").unwrap();
        let after = state(&manager.prefix, "1");
        assert!(manager.commit(after.clone()).is_err());
        assert_eq!(
            fs::read_to_string(manager.prefix.join("bin/jq")).unwrap(),
            "existing"
        );
        fs::remove_file(manager.prefix.join("bin/jq")).unwrap();
        fs::remove_dir(manager.prefix.join("bin")).unwrap();
        symlink(root.path(), manager.prefix.join("bin")).unwrap();
        assert!(manager.commit(after).is_err());
        assert!(!root.path().join("jq").exists());
        assert!(manager.state.is_empty());
    }
}
