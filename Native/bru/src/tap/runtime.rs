//! Snapshot the signed runtime before verifying it so an app update cannot mix
//! an interpreter from one release with Ruby sources from another.
use super::Result;
use std::{
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    process::Command,
};

pub(super) struct Runtime {
    _snapshot: tempfile::TempDir,
    pub binary: PathBuf,
    pub library: PathBuf,
    pub arch_library: PathBuf,
}

impl Runtime {
    pub fn open_in(parent: &Path) -> Result<Self> {
        let executable = std::env::current_exe()?;
        let contents = executable
            .ancestors()
            .find(|path| {
                path.file_name().is_some_and(|name| name == "Contents")
                    && path
                        .parent()
                        .and_then(Path::extension)
                        .is_some_and(|ext| ext == "app")
            })
            .unwrap_or(Path::new("/Applications/IrnBru.app/Contents"));
        let source = contents.join("Helpers/FormulaRuby.app");
        let snapshot = tempfile::Builder::new()
            .permissions(std::fs::Permissions::from_mode(0o700))
            .tempdir_in(parent)?;
        let bundle = snapshot.path().canonicalize()?.join("FormulaRuby.app");
        // The installer recognizes affected packages only on the first log
        // line. Return child diagnostics through the worker's attributed error.
        let copy = Command::new("/bin/cp")
            .env_clear()
            .args(["-cR"])
            .arg(&source)
            .arg(&bundle)
            .output()?;
        if !copy.status.success() {
            let detail = String::from_utf8_lossy(&copy.stderr);
            return Err(format!("unable to copy the bundled formula Ruby runtime: {}", detail.trim()).into());
        }
        for entry in walkdir::WalkDir::new(&bundle).follow_root_links(false) {
            let kind = entry?.file_type();
            if !kind.is_file() && !kind.is_dir() {
                return Err("unexpected file type in formula Ruby runtime".into());
            }
        }
        let pin: serde_json::Value = serde_json::from_str(include_str!("ruby-pin.json"))?;
        let requirement = include_str!("ruby-requirement.txt")
            .trim()
            .replace("{sha256}", pin["sha256"].as_str().unwrap());
        let requirement = format!("{requirement} and info[IrnBruHomebrewRevision] = \"{}\"", include_str!("brew-revision.txt").trim());
        let requirement = format!(r#"{requirement} and info[IrnBruPythonTools] = "{}""#, crate::preparation::hash(include_bytes!("python/tools.json")));
        let verification = Command::new("/usr/bin/codesign")
            .env_clear()
            .args(["--verify", "--strict", "--deep"])
            .arg(format!("-R={requirement}"))
            .arg(&bundle)
            .output()?;
        if !verification.status.success() {
            let detail = String::from_utf8_lossy(&verification.stderr);
            return Err(format!("formula Ruby runtime signature or release pin mismatch: {}", detail.trim()).into());
        }
        let library = bundle.join("Contents/Resources/stdlib");
        Ok(Self {
            _snapshot: snapshot,
            binary: bundle.join("Contents/MacOS/ruby"),
            arch_library: library.join(pin["arch"].as_str().unwrap()),
            library,
        })
    }
}
