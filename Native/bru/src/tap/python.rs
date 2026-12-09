//! Release the offline wheel builder with the selected core interpreter.
use super::build_dependencies::Closure;
use crate::Result;
use serde::Deserialize;
use std::{ffi::CString, io::Read, os::unix::process::CommandExt, path::Path, process::Command};

pub(crate) fn version(dependency: &str) -> Option<&str> {
    let version = dependency.strip_prefix("python@")?;
    let minor = version.strip_prefix("3.")?;
    (!minor.is_empty() && minor.bytes().all(|b| b.is_ascii_digit())).then_some(version)
}

#[derive(Deserialize)]
struct Request {
    dependency: String,
    closure: Closure,
    count: usize,
    store: String,
}

pub fn child(args: &[String]) -> Result<()> {
    let [job, output, tools] = args else {
        return Err("invalid Python workspace".into());
    };
    let job = Path::new(job);
    let output = Path::new(output);
    if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() }
        || job.canonicalize()? != job
        || job.parent() != output.parent()
    {
        return Err("invalid Python build identity or workspace".into());
    }
    let mut input = Vec::new();
    std::io::stdin().take(65537).read_to_end(&mut input)?;
    if input.len() > 65536 {
        return Err("oversized Python build request".into());
    }
    let request: Request = serde_json::from_slice(&input)?;
    request.closure.validate(output)?;
    let version = version(&request.dependency).ok_or("invalid Python dependency")?;
    let keg = request
        .closure
        .0
        .get(&request.dependency)
        .ok_or("missing selected Python")?;
    // Framework builds use a posix_spawn trampoline in bin/python. Execute its
    // interpreter directly so build backends retain the no-fork sandbox.
    let framework = keg.join(format!("Frameworks/Python.framework/Versions/{version}/Resources/Python.app/Contents/MacOS/Python"));
    let binary = if framework.is_file() { framework } else { keg.join(format!("bin/python{version}")) }.canonicalize()?;
    if !binary.starts_with(keg)
        || !binary.is_file()
        || request.count > 4096
        || super::homebrew::qualified(&request.store).is_none()
    {
        return Err("invalid Python build inputs".into());
    }
    let mut profile = include_str!("python/build.sb").to_owned();
    for (key, path) in [
        ("PYTHON", binary.clone()),
        ("TOOLS", Path::new(tools).to_owned()),
        ("INPUTS", job.join("python-inputs")),
        ("WORK", job.join("python-work")),
        ("ARCHIVE", job.join("archive")),
        ("KEG", job.join("keg")),
        ("SIGNAL", job.join("requests/python-options")),
    ] {
        profile = profile.replace(
            &format!("(param \"{key}\")"),
            &serde_json::to_string(&path)?,
        );
    }
    for dir in request.closure.0.values() {
        profile.push_str(&format!(
            "\n(allow file-read* file-map-executable (subpath {}))",
            serde_json::to_string(dir)?
        ));
    }
    let libraries = request.closure.library_dirs()?;
    crate::preparation_sandbox::apply(&CString::new(profile)?)?;
    Err(Command::new(binary)
        .env("DYLD_LIBRARY_PATH", std::env::join_paths(libraries)?)
        .env("DYLD_FRAMEWORK_PATH", keg.join("Frameworks"))
        .args(["-IBS"])
        .arg(Path::new(tools).join("build.py"))
        .arg(job)
        .arg(request.store)
        .arg(request.count.to_string())
        .arg("0")
        .exec()
        .into())
}
