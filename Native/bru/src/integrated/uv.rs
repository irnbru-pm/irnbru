use crate::{
    Result,
    uv::{MANAGER, PREFIX, version},
};
use std::{
    env,
    ffi::{OsStr, OsString},
    fs,
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
};

fn installed(opt: &Path) -> Vec<(String, PathBuf)> {
    let mut matches = Vec::new();
    for entry in fs::read_dir(opt).into_iter().flatten().flatten() {
        let name = entry.file_name();
        let Some(v) = name.to_str().and_then(|s| s.strip_prefix(PREFIX)) else {
            continue;
        };
        if version(v).is_some() && entry.path().join("bin/python3").is_file() {
            matches.push((v.to_owned(), entry.path().join("bin")));
        }
    }
    matches.sort_by_key(|(v, _)| std::cmp::Reverse(version(v)));
    matches
}

fn targets(args: &[OsString]) -> Option<Vec<&str>> {
    let [python, install, versions @ ..] = args else {
        return None;
    };
    if python != "python" || install != "install" || versions.is_empty() {
        return None;
    }
    versions
        .iter()
        .map(|v| {
            let v = v.to_str()?;
            (version(v).is_some() || version(&format!("{v}.0")).is_some()).then_some(v)
        })
        .collect()
}

// Ask this exact release for its stable, native CPython builds. The worker
// independently resolves the exact request using the same bundled index.
fn resolve(manager: &Path, target: &str) -> Option<String> {
    let out = Command::new(manager)
        .args([
            "--no-config",
            "--offline",
            "python",
            "list",
            target,
            "--only-downloads",
            "--all-versions",
            "--output-format",
            "json",
        ])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let rows: Vec<serde_json::Value> = serde_json::from_slice(&out.stdout).ok()?;
    rows.into_iter()
        .filter_map(|row| {
            let v = row["version"].as_str()?;
            version(v)?;
            (row["key"] == format!("cpython-{v}-macos-aarch64-none")
                && (v == target || v.starts_with(&format!("{target}."))))
            .then(|| v.to_owned())
        })
        .max_by_key(|v| version(v))
}

fn custom_install() -> bool {
    [
        "UV_PYTHON_INSTALL_DIR",
        "UV_PYTHON_INSTALL_MIRROR",
        "UV_PYTHON_DOWNLOADS_JSON_URL",
        "UV_PYTHON_CPYTHON_BUILD",
        "UV_PYTHON_ARCH",
        "UV_OFFLINE",
        "UV_PYTHON_DOWNLOADS",
    ]
    .iter()
    .any(|key| env::var_os(key).is_some())
}

pub(super) fn run(tool: &OsStr, args: Vec<OsString>) -> Result<()> {
    let installed = installed(Path::new("/opt/bru/opt"));
    if tool == "uv"
        && !custom_install()
        && let Some(targets) = targets(&args)
        && let Some(versions) = targets
            .iter()
            .map(|v| resolve(Path::new(MANAGER), v))
            .collect::<Option<Vec<_>>>()
    {
        super::require_normal_user()?;
        for v in versions {
            if installed.iter().any(|(current, _)| current == &v) {
                eprintln!("Python {v} is already installed at /opt/bru/opt/{PREFIX}{v}");
                continue;
            }
            let reply = super::request("bottle-install", &format!("uv:{v}"))?;
            eprintln!(
                "{}",
                reply["result"]
                    .as_str()
                    .ok_or("invalid Python installation reply")?
            );
        }
        return Ok(());
    }

    let mut cmd = Command::new(Path::new("/opt/bru/opt/uv/bin").join(tool));
    if !installed.is_empty() && env::var_os("UV_PYTHON_SEARCH_PATH").is_none() {
        let path = env::var_os("PATH").unwrap_or_default();
        let search = installed
            .into_iter()
            .map(|(_, bin)| bin)
            .chain(env::split_paths(&path));
        cmd.env("UV_PYTHON_SEARCH_PATH", env::join_paths(search)?);
    }
    Err(cmd.args(args).exec().into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn delegates_only_plain_native_installs() {
        let parse = |s: &str| {
            targets(&s.split_whitespace().map(OsString::from).collect::<Vec<_>>()).is_some()
        };
        assert!(parse("python install 3.13 3.12.10"));
        for s in [
            "run python install 3.13",
            "python install",
            "python install 3.13 --default",
            "python install 3.13t",
            "python install pypy",
            "python install 3.13/../../x",
            "python install 3.12 3.13.0rc1",
            "python list 3.13",
        ] {
            assert!(!parse(s));
        }
    }
}
