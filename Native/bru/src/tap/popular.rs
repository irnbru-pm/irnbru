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
    formula_sha256: String,
    dependencies: Vec<String>,
    conflicts: Vec<String>,
    requirements: Vec<String>,
    operations: Vec<Value>,
    files: Vec<Member>,
    #[serde(default)]
    links: BTreeMap<String, String>,
    pub bottle_tag: Option<String>,
    pub archive_members: Option<Vec<String>>,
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
    let sources = [
        ("opencode", include_str!("popular/opencode.rb")),
        ("helm-docs", include_str!("popular/helm-docs.rb")),
        ("gogcli", include_str!("popular/gogcli.rb")),
        ("flux", include_str!("popular/flux.rb")),
        ("notesmd-cli", include_str!("popular/notesmd-cli.rb")),
        ("remindctl", include_str!("popular/remindctl.rb")),
        ("goplaces", include_str!("popular/goplaces.rb")),
        ("gifgrep", include_str!("popular/gifgrep.rb")),
        ("ddev", include_str!("popular/ddev.rb")),
        ("imsg", include_str!("popular/imsg.rb")),
        ("bun", include_str!("popular/bun.rb")),
        ("opencode-v2", include_str!("popular/opencode-v2.rb")),
        ("applesimutils", include_str!("popular/applesimutils.rb")),
    ];
    sources
        .into_iter()
        .map(|(name, source)| {
            let p = &PINS[name];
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
        if !artifact_ok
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
        if self.operations.iter().any(|op| op.get("run").is_some()) {
            super::completion::pin(tap.store)
                .ok_or("missing reviewed command")?
                .validate(tap.name, model)?;
        }
        let formula=serde_json::from_value(json!({"name":tap.store,"versions":{"stable":self.version},"dependencies":self.dependencies,"bottle":{"stable":{"files":{}}}})).map_err(|e|e.to_string())?;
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
        if self.url.ends_with(".zip") {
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
            if let Some(target) = op["wrapper"].as_str() {
                super::write_wrapper(stage, tap, target)?;
            }
        }
        if super::completion::pin(tap.store).is_some() {
            commands.generate(tap, stage)?;
        }
        // Reproduce reviewed in-keg links without granting the vendor process write access.
        for (path, target) in &self.links {
            std::os::unix::fs::symlink(target, stage.join(path))?;
        }
        Ok(())
    }
}
