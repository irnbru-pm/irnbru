use super::{Identity, Result, hash, manifest};
use crate::uv::{MANAGER, PREFIX, version};
use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
};

pub(super) fn prepare(v: String, names: &[String], output: &Path) -> Result<()> {
    prepare_using(&v, names, output, Path::new(MANAGER))
}

fn prepare_using(v: &str, names: &[String], output: &Path, manager: &Path) -> Result<()> {
    let (minor, _) = version(v).ok_or("expected an exact stable CPython version")?;
    let name = format!("{PREFIX}{v}");
    if names != [name.as_str()] {
        return Err("Python request identity mismatch".into());
    }
    let work = output.parent().ok_or("missing Python workspace")?;
    let store = work.canonicalize()?.join("python");
    let status = Command::new(manager.canonicalize()?)
        .env_clear()
        .env("HOME", work)
        .env("TMPDIR", work)
        .env("UV_CACHE_DIR", work.join("cache"))
        .current_dir(work)
        .stdin(Stdio::null())
        .args([
            "--no-config",
            "python",
            "install",
            "--no-bin",
            "--install-dir",
        ])
        .arg(&store)
        .arg(format!("cpython-{v}-macos-aarch64-none"))
        .status()?;
    if !status.success() {
        return Err(format!("uv could not install CPython {v}").into());
    }
    let tree = store.join(format!("cpython-{v}-macos-aarch64-none"));
    let build = fs::read_to_string(tree.join("BUILD"))?;
    if build.len() != 8 || !build.bytes().all(|b| b.is_ascii_digit()) {
        return Err("invalid CPython build".into());
    }

    // uv writes absolute paths at install time. Never execute the staged Python.
    let prefix = format!("/opt/bru/pkg/{name}/{v}");
    let lib = format!("lib/libpython3.{minor}.dylib");
    let config = tree.join(format!(
        "lib/python3.{minor}/_sysconfigdata__darwin_darwin.py"
    ));
    let original = fs::read_to_string(&config)?;
    let from = tree.to_str().ok_or("invalid staging path")?;
    if !original.contains(from) {
        return Err("uv staged unexpected CPython build metadata".into());
    }
    fs::write(&config, original.replace(from, &prefix))?;
    zb_io::extraction::patch::macos::set_install_name(
        &tree.join(&lib),
        &format!("{prefix}/{lib}"),
    )?;

    let mut prepared = manifest(&tree, "{}")?;
    let digest = hash(&serde_json::to_vec(&prepared.entries)?);
    prepared.identity = serde_json::to_string(&Identity {
        recipe: "uv-python-v1".into(),
        name: name.clone(),
        version: v.into(),
        bottle_url: format!(
            "https://github.com/astral-sh/python-build-standalone/releases/tag/{build}"
        ),
        bottle_tag: "uv".into(),
        bottle_digest: digest.clone(),
        version_scheme: None,
        metadata_digest: hash(build.as_bytes()),
        preparation_digest: Some(digest),
        dependencies: vec![],
        preparation_notices: vec![format!(
            "CPython {v} from Astral python-build-standalone build {build}. Install for all users at {prefix}."
        )],
        formula_review: None,
        service: None,
        tap_metadata: None,
        tap_conflicts: vec![],
        cask_binaries: None,
        keg_only: true,
        postgresql_links: None,
    })?;
    let rack = output.join("pkg").join(&name);
    fs::create_dir_all(&rack)?;
    fs::rename(tree, rack.join(v))?;
    fs::write(
        rack.join(format!("{v}.json")),
        serde_json::to_vec(&prepared)?,
    )?;
    fs::write(
        output.join("plan.json"),
        serde_json::to_vec(&serde_json::json!({
            "format":1,"requested":names,"generations":{name:v}
        }))?,
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_mismatched_and_non_exact_requests_before_execution() {
        for v in ["3.13", "3.13.2", "../3.13.1", "3.13.1t"] {
            assert!(
                prepare_using(
                    v,
                    &["uv-python@3.13.1".into()],
                    Path::new("/"),
                    Path::new("/")
                )
                .is_err()
            );
        }
    }

    #[test]
    #[ignore = "downloads real CPython builds with a staged signed uv"]
    fn prepare_uv_pythons() -> Result<()> {
        let base = std::path::PathBuf::from(std::env::var("BRU_UV_TEST_ROOT")?);
        for v in ["3.12.16", "3.13.18"] {
            let work = base.join(v);
            fs::create_dir(&work)?;
            prepare_using(
                v,
                &[format!("{PREFIX}{v}")],
                &work.join("output"),
                &base.join("uv"),
            )?;
        }
        Ok(())
    }
}
