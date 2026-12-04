//! Reviewed releases with literal archive-to-keg mappings. Only embedded
//! destinations are opened. A recipe change must still match the reviewed plan.
use super::{Package, PackageSource, Release, Result, TapFormula};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::Read,
    os::unix::fs::PermissionsExt,
    path::Path,
    sync::{LazyLock, OnceLock},
};

#[derive(Deserialize)]
pub(super) struct Pin {
    qualified: String,
    store: String,
    revision: String,
    version: String,
    url: String,
    sha256: String,
    pub size: u64,
    pub download_url: Option<String>,
    using: Option<String>,
    formula_sha256: String,
    dependencies: Vec<String>,
    conflicts: Vec<String>,
    requirements: Vec<String>,
    operations: Vec<Value>,
    files: Vec<Member>,
    #[serde(default)]
    links: BTreeMap<String, String>,
    #[serde(default)]
    generated: BTreeMap<String, Generated>,
    pub bottle_tag: Option<String>,
    pub archive_members: Option<Vec<String>>,
}

#[derive(Deserialize)]
struct Generated {
    resource: String,
    size: u64,
}

#[derive(Deserialize)]
struct Member {
    member: String,
    to: String,
    executable: bool,
}

static PINS: LazyLock<BTreeMap<String, Pin>> = LazyLock::new(|| {
    serde_json::from_str(include_str!(
        "../../../../Sources/IrnBruInstallation/PopularArchives.json"
    ))
    .expect("invalid signed archive pins")
});

pub(super) static FORMULAE: LazyLock<Vec<TapFormula>> = LazyLock::new(|| {
    let sources: &[(&str, &str)] = include!(concat!(env!("OUT_DIR"), "/tap-rb.rs"));
    PINS.iter()
        .map(|(name, p)| {
            let source = sources
                .iter()
                .find(|(key, _)| key == name)
                .expect("missing signed tap source")
                .1;
            TapFormula {
                qualified: &p.qualified,
                store: &p.store,
                name,
                source,
                revision: &p.revision,
                release: Release::Popular(p),
                model: OnceLock::new(),
            }
        })
        .collect()
});

impl Pin {
    pub(super) fn check_host(&self) -> Result<()> {
        for requirement in &self.requirements {
            if let Some(minimum) = requirement.strip_prefix("xcode >= ") {
                // xcodebuild consults the selected developer directory. Invoke it
                // before confinement, with fixed arguments and no caller environment.
                let output = std::process::Command::new("/usr/bin/xcodebuild")
                    .env_clear()
                    .args(["-version"])
                    .output()?;
                let version = std::str::from_utf8(&output.stdout)?
                    .lines()
                    .find_map(|line| line.strip_prefix("Xcode "));
                let components = |v: &str| {
                    v.split('.')
                        .map(str::parse::<u32>)
                        .collect::<std::result::Result<Vec<_>, _>>()
                };
                if !output.status.success()
                    || version.map(components).transpose()?.is_none_or(|v| {
                        let required = components(minimum).expect("invalid reviewed Xcode version");
                        v.iter()
                            .copied()
                            .chain(std::iter::repeat(0))
                            .take(required.len())
                            .cmp(required)
                            == std::cmp::Ordering::Less
                    })
                {
                    return Err(
                        format!("{} requires Xcode {minimum} or newer", self.qualified).into(),
                    );
                }
            }
        }
        Ok(())
    }

    pub fn package(&self, tap: &TapFormula, model: &Value) -> std::result::Result<Package, String> {
        let artifact_ok = match &self.bottle_tag {
            Some(tag) => {
                model["bottle"]["tag"] == *tag
                    && model["bottle"]["sha256"] == self.sha256
                    && model["bottle"]["root_url"].as_str().is_some_and(|root| {
                        self.url
                            == format!("{root}/{}-{}.{tag}.bottle.tar.gz", tap.name, self.version)
                    })
            }
            None => model["url"] == self.url && model["sha256"] == self.sha256,
        };
        if self.using.as_deref() == Some("nounzip")
            && self.download_url.as_ref().is_some_and(|url| {
                !model["mirrors"]
                    .as_array()
                    .is_some_and(|mirrors| mirrors.contains(&json!(url)))
            })
        {
            return Err("reviewed raw download mirror is absent from the formula".into());
        }
        if model.get("using").and_then(Value::as_str) != self.using.as_deref()
            || !artifact_ok
            || model["version"] != self.version
            || model["commit"] != self.revision
            || model["formula_sha256"] != self.formula_sha256
            || model["dependencies"] != json!(self.dependencies)
            || model["conflicts"] != json!(self.conflicts)
            || model["operations"] != json!(self.operations)
            || model.get("requirements").cloned().unwrap_or(json!([])) != json!(self.requirements)
        {
            return Err(format!(
                "{} differs from its reviewed archive plan",
                tap.qualified
            ));
        }
        if self.operations.iter().any(|op| {
            op.get("run").is_some()
                && !op["to"]
                    .as_str()
                    .is_some_and(|dest| self.generated.contains_key(dest))
        }) {
            super::completion::pin(tap.store)
                .ok_or("missing reviewed command")?
                .validate(tap.name, model)?;
        }
        let dependencies = self
            .dependencies
            .iter()
            .map(|name| {
                if name.contains('/') {
                    super::by_qualified(name)
                        .map(|tap| tap.store)
                        .ok_or_else(|| format!("unenrolled tap dependency: {name}"))
                } else {
                    Ok(name.as_str())
                }
            })
            .collect::<std::result::Result<Vec<_>, _>>()?;
        let formula = serde_json::from_value(json!({
            "name": tap.store, "versions": {"stable": self.version},
            "dependencies": dependencies, "bottle": {"stable": {"files": {}}}
        }))
        .map_err(|e| e.to_string())?;
        Ok(Package {
            formula,
            metadata: model.clone(),
            source: PackageSource::TapArchive(zb_core::SelectedBottle {
                url: self.url.clone(),
                sha256: self.sha256.clone(),
                tag: format!("tap-{}", self.revision),
                cellar: None,
            }),
        })
    }

    pub fn install(
        &self,
        download: fs::File,
        stage: &Path,
        tap: &TapFormula,
        commands: &mut super::completion::Commands,
    ) -> Result<()> {
        let mut remaining: BTreeMap<_, _> =
            self.files.iter().map(|f| (f.member.as_str(), f)).collect();
        let selected: BTreeSet<_> = remaining.keys().copied().collect();
        let mut copy =
            |name: &str, regular: bool, size: u64, stream: &mut dyn Read| -> Result<()> {
                let name = name.strip_prefix("./").unwrap_or(name);
                // AppleDouble sidecars can carry an executable mode in macOS bottles.
                if name.split('/').any(|part| part.starts_with("._")) {
                    return Ok(());
                }
                if !selected.contains(name) {
                    return Ok(());
                }
                let f = remaining.remove(name).ok_or("duplicate reviewed member")?;
                if !regular {
                    return Err("expected a regular archive member".into());
                }
                let path = stage.join(&f.to);
                fs::create_dir_all(path.parent().unwrap())?;
                let mut out = fs::File::create_new(path)?;
                super::copy_binary(stream, size, &mut out)?;
                out.set_permissions(fs::Permissions::from_mode(if f.executable {
                    0o755
                } else {
                    0o644
                }))?;
                Ok(())
            };
        if self.using.as_deref() == Some("nounzip") {
            let name = self
                .url
                .rsplit('/')
                .next()
                .ok_or("missing raw download name")?;
            let size = download.metadata()?.len();
            copy(name, true, size, &mut &download)?;
        } else if self.using.is_some() {
            return Err("unsupported download strategy".into());
        } else if self.url.ends_with(".zip") {
            let mut z = zip::ZipArchive::new(download)?;
            for i in 0..z.len() {
                let mut m = z.by_index(i)?;
                let name = m.name()?.into_owned();
                copy(
                    &name,
                    m.unix_mode()
                        .is_some_and(|mode| mode & 0o170000 == 0o100000),
                    m.size(),
                    &mut m,
                )?;
            }
        } else {
            let reader = flate2::read::GzDecoder::new(download).take(1024 * 1024 * 1024);
            for m in tar::Archive::new(reader).entries()?.raw(true) {
                let mut m = m?;
                let bytes = m.path_bytes().into_owned();
                copy(
                    std::str::from_utf8(&bytes)?,
                    m.header().entry_type().is_file(),
                    m.size(),
                    &mut m,
                )?;
            }
        }
        if !remaining.is_empty() {
            return Err("reviewed archive member missing".into());
        }
        for op in &self.operations {
            if let Some(mode) = op["chmod"].as_u64() {
                let dest = op["to"].as_str().ok_or("missing mode destination")?;
                let member = self
                    .files
                    .iter()
                    .find(|m| m.to == dest)
                    .ok_or("unreviewed mode destination")?;
                if !matches!(mode, 0o444 | 0o644 | 0o555 | 0o755)
                    || member.executable != (mode & 0o111 != 0)
                {
                    return Err("unsupported reviewed file mode".into());
                }
                fs::set_permissions(stage.join(dest), fs::Permissions::from_mode(mode as u32))?;
            }
            if let Some(target) = op["wrapper"].as_str() {
                super::write_wrapper(stage, tap, target)?;
            }
        }
        if super::completion::pin(tap.store).is_some() {
            commands.generate(tap, stage)?;
        }
        for (dest, file) in &self.generated {
            let resources: &[(&str, &[u8])] = include!(concat!(env!("OUT_DIR"), "/tap-gz.rs"));
            let bytes = resources
                .iter()
                .find(|(key, _)| *key == file.resource)
                .ok_or("missing signed completion resource")?
                .1;
            let path = stage.join(dest);
            fs::create_dir_all(path.parent().unwrap())?;
            super::copy_binary(
                flate2::read::GzDecoder::new(bytes),
                file.size,
                &mut fs::File::create_new(path)?,
            )?;
        }
        // Reproduce reviewed in-keg links without granting the vendor process write access.
        for (path, target) in &self.links {
            let path = stage.join(path);
            fs::create_dir_all(path.parent().unwrap())?;
            std::os::unix::fs::symlink(target, path)?;
        }
        Ok(())
    }
}
