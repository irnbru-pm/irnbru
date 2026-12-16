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
    let versions: Vec<_> = versions.iter().filter(|arg| *arg != "--no-bin").collect();
    if versions.is_empty() {
        return None;
    }
    versions
        .into_iter()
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

// Match uv's user-level executable location. Never replace an unrelated
// command or ask the privileged helper to follow a user-controlled path.
fn link_python(dir: &Path, v: &str) -> Result<()> {
    let (minor, _) = version(v).ok_or("invalid Python version")?;
    let executable = format!("python3.{minor}");
    let target = format!("/opt/bru/opt/{PREFIX}{v}/bin/{executable}");
    fs::create_dir_all(dir)?;
    let path = dir.join(&executable);
    match std::os::unix::fs::symlink(&target, &path) {
        Ok(()) => return Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => (),
        Err(e) => return Err(e.into()),
    }
    let old = fs::read_link(&path).ok();
    if let Some(previous) = old
        .as_deref()
        .and_then(Path::to_str)
        .and_then(|s| s.strip_prefix("/opt/bru/opt/uv-python@"))
        .and_then(|s| s.strip_suffix(&format!("/bin/{executable}")))
        .and_then(version)
        .filter(|(m, _)| *m == minor)
    {
        if Some(previous) < version(v) || !path.exists() {
            let temp = tempfile::tempdir_in(dir)?;
            let link = temp.path().join(&executable);
            std::os::unix::fs::symlink(&target, &link)?;
            fs::rename(link, path)?;
        }
    } else {
        eprintln!("warning: leaving existing {} unchanged", path.display());
    }
    Ok(())
}

fn bin_dir() -> Result<PathBuf> {
    let out = Command::new(MANAGER)
        .args(["python", "dir", "--bin"])
        .output()?;
    let path = PathBuf::from(String::from_utf8(out.stdout)?.trim_end_matches('\n'));
    if !out.status.success() || !path.is_absolute() {
        return Err("cannot locate uv's Python bin directory".into());
    }
    Ok(path)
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
        let bin = if args.iter().any(|s| s == "--no-bin")
            || env::var_os("UV_PYTHON_INSTALL_BIN").is_some_and(|s| s == "0" || s == "false")
        {
            None
        } else {
            Some(bin_dir()?)
        };
        let mut seen = std::collections::HashSet::new();
        for v in versions.into_iter().filter(|v| seen.insert(v.clone())) {
            if installed.iter().any(|(current, _)| current == &v) {
                eprintln!("Python {v} is already installed at /opt/bru/opt/{PREFIX}{v}");
            } else {
                let reply = super::request("bottle-install", &format!("uv:{v}"))?;
                eprintln!(
                    "{}",
                    reply["result"]
                        .as_str()
                        .ok_or("invalid Python installation reply")?
                );
            }
            if let Some(bin) = &bin {
                link_python(bin, &v)?;
            }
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
    fn leaves_existing_python_commands_alone() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let bin = tmp.path();
        fs::write(bin.join("python3.13"), "existing")?;
        link_python(bin, "3.13.1")?;
        assert_eq!(fs::read_to_string(bin.join("python3.13"))?, "existing");
        link_python(bin, "3.12.1")?;
        link_python(bin, "3.12.2")?;
        assert_eq!(
            fs::read_link(bin.join("python3.12"))?,
            Path::new("/opt/bru/opt/uv-python@3.12.2/bin/python3.12")
        );
        Ok(())
    }

    #[test]
    fn delegates_only_plain_native_installs() {
        let parse = |s: &str| {
            targets(&s.split_whitespace().map(OsString::from).collect::<Vec<_>>()).is_some()
        };
        assert!(parse("python install 3.13 3.12.10"));
        assert!(parse("python install --no-bin 3.13"));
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
