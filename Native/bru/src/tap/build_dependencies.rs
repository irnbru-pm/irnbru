//! Exact keg locations for a build tool and its resolved runtime dependencies.
use crate::{Result, preparation::Identity};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

#[derive(Serialize, Deserialize)]
pub(crate) struct Closure(pub BTreeMap<String, PathBuf>);

pub(crate) fn roots(package: &crate::catalog::Package) -> Result<Vec<String>> {
    let Some(value) = package.metadata.get("build_dependencies") else {
        return Ok(Vec::new());
    };
    let names: Vec<String> = serde_json::from_value(value.clone())?;
    if names.len() > 32 {
        return Err("too many formula build tools".into());
    }
    for name in &names {
        crate::policy::core_name(name)?;
    }
    Ok(names)
}

impl Closure {
    pub fn staged(
        roots: &[String],
        identities: &BTreeMap<String, Identity>,
        output: &Path,
        reused: &BTreeMap<String, PathBuf>,
    ) -> Result<Self> {
        let mut paths = BTreeMap::new();
        let mut pending: Vec<_> = roots.iter().map(String::as_str).collect();
        while let Some(name) = pending.pop() {
            if paths.contains_key(name) {
                continue;
            }
            let id = identities.get(name).ok_or("missing build dependency")?;
            if id.recipe != "full-bottle-v7" {
                return Err("builder requires a verified core dependency".into());
            }
            paths.insert(
                name.to_owned(),
                reused
                    .get(name)
                    .cloned()
                    .unwrap_or_else(|| output.join(format!("prepare-{name}"))),
            );
            pending.extend(id.dependencies.iter().map(|d| d.name.as_str()));
        }
        Ok(Self(paths))
    }

    // Local formula preview prepares a separate, completed transaction for the tool.
    pub fn from_plan(output: &Path) -> Result<Self> {
        #[derive(Deserialize)]
        struct Plan {
            generations: BTreeMap<String, String>,
        }
        let plan: Plan = serde_json::from_slice(&fs::read(output.join("plan.json"))?)?;
        let output = output.canonicalize()?;
        Ok(Self(
            plan.generations
                .into_iter()
                .map(|(name, version)| {
                    let keg = output.join("pkg").join(&name).join(version);
                    (name, keg)
                })
                .collect(),
        ))
    }

    // dyld searches overrides by basename. Refuse ambiguous libraries instead
    // of letting graph traversal order decide which generation gets loaded.
    pub fn library_dirs(&self) -> Result<Vec<PathBuf>> {
        let mut dirs = Vec::new();
        let mut names = BTreeMap::new();
        for keg in self.0.values() {
            let lib = keg.join("lib");
            if !lib.is_dir() {
                continue;
            }
            if lib.canonicalize()? != lib {
                return Err("unexpected build dependency library directory".into());
            }
            for entry in fs::read_dir(&lib)? {
                let path = entry?.path();
                if !path.extension().is_some_and(|ext| ext == "dylib") {
                    continue;
                }
                let target = path.canonicalize()?;
                if !self.0.values().any(|root| target.starts_with(root)) {
                    return Err("build library points outside the resolved dependencies".into());
                }
                let name = path.file_name().unwrap().to_owned();
                if let Some(previous) = names.insert(name, target.clone())
                    && previous != target
                {
                    return Err(
                        format!("ambiguous build dependency library: {}", path.display()).into(),
                    );
                }
            }
            dirs.push(lib);
        }
        Ok(dirs)
    }

    pub fn validate(&self, output: &Path) -> Result<()> {
        for (name, path) in &self.0 {
            crate::policy::core_name(name)?;
            let version = path.file_name().ok_or("missing dependency version")?;
            let staged = output.join(format!("prepare-{name}"));
            let completed = output.join("pkg").join(name).join(version);
            let published = Path::new("/opt/bru/pkg").join(name).join(version);
            if (path != &staged && path != &completed && path != &published)
                || path.canonicalize()? != *path
                || !path.is_dir()
            {
                return Err("invalid resolved build dependency location".into());
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn confines_library_search_to_unique_selected_files() {
        let temp = tempfile::tempdir().unwrap();
        let output = temp.path().canonicalize().unwrap();
        let first = output.join("prepare-first");
        let second = output.join("prepare-second");
        for keg in [&first, &second] {
            fs::create_dir_all(keg.join("lib")).unwrap();
        }
        let deps = Closure(BTreeMap::from([
            ("first".into(), first.clone()),
            ("second".into(), second.clone()),
        ]));
        deps.validate(&output).unwrap();
        fs::write(first.join("lib/one.dylib"), []).unwrap();
        symlink("one.dylib", first.join("lib/alias.dylib")).unwrap();
        assert_eq!(deps.library_dirs().unwrap().len(), 2);
        fs::write(second.join("lib/one.dylib"), []).unwrap();
        assert!(deps.library_dirs().is_err());
        fs::remove_file(second.join("lib/one.dylib")).unwrap();
        fs::write(output.join("unselected"), []).unwrap();
        symlink("../../unselected", second.join("lib/outside.dylib")).unwrap();
        assert!(deps.library_dirs().is_err());
        assert!(
            Closure(BTreeMap::from([("first".into(), second)]))
                .validate(&output)
                .is_err()
        );
    }
}
