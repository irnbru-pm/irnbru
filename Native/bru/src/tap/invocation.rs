//! One bounded vendor invocation. Only a trusted preparation worker can release
//! the child, and the vendor program inherits no network or approval channel.
use crate::Result;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    ffi::CString,
    io::Read,
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
};

#[derive(Deserialize, Serialize)]
pub(super) struct Invocation {
    pub digest: String,
    pub args: Vec<String>,
    #[serde(default)]
    pub size: Option<u64>,
    pub shell: Option<String>,
    pub prefix_env: Vec<String>,
    #[serde(default)]
    pub build_home: bool,
}

#[derive(Serialize, Deserialize)]
pub(super) struct Release {
    pub invocation: Invocation,
    pub member: PathBuf,
}

pub fn child(args: &[String]) -> Result<()> {
    let [root, slot] = args else {
        return Err("invalid tool invocation".into());
    };
    if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() }
        || !["bash", "zsh", "fish"].contains(&slot.as_str())
    {
        return Err("invalid tool identity".into());
    }
    let root = Path::new(root);
    if !root.is_absolute() || root.canonicalize()? != root {
        return Err("invalid tool workspace".into());
    }
    let max_fd = unsafe { libc::getdtablesize() };
    if max_fd < 3 {
        return Err("invalid descriptor limit".into());
    }
    for fd in 3..max_fd {
        unsafe {
            libc::close(fd);
        }
    }
    let mut input = Vec::new();
    std::io::stdin().take(16385).read_to_end(&mut input)?;
    if input.len() > 16384 {
        return Err("tool invocation exceeds limit".into());
    }
    let release: Release = serde_json::from_slice(&input)?;
    let call = release.invocation;
    let vendor = root.join("vendor");
    let exe = vendor.join(&release.member);
    if !release
        .member
        .components()
        .all(|part| matches!(part, std::path::Component::Normal(_)))
        || !exe.starts_with(&vendor)
        || exe.canonicalize()? != exe
        || !exe.is_file()
        || call.args.len() > 64
        || call.args.iter().any(|s| s.contains('\0'))
        || call
            .shell
            .as_deref()
            .is_some_and(|s| !["bash", "zsh", "fish", "pwsh"].contains(&s))
        || call.prefix_env.len() > 8
        || call.prefix_env.iter().any(|k| {
            !k.ends_with("_INSTALL")
                || !k.bytes().all(|b| b.is_ascii_uppercase() || b == b'_')
                || k.starts_with("DYLD_")
        })
    {
        return Err("invalid verified tool invocation".into());
    }
    let scratch = root.join("tool-output").join(slot);
    let quote = |p: &Path| serde_json::to_string(p);
    let mut profile = include_str!("completion.sb")
        .replace(
            "REVIEWED_READ_SCOPE",
            &format!("(literal {})", quote(&exe)?),
        )
        .replace("(param \"TOOL\")", &quote(&exe)?)
        + &format!(
            "\n(allow file-read* file-write* (subpath {}))\n(deny file-write-setugid)\n(allow file-write-create (require-all (vnode-type SYMLINK) (subpath {})))",
            quote(&scratch)?,
            quote(&vendor)?
        );
    let mut home = Path::new("/var/empty").to_owned();
    let mut file_limit = 8 << 20;
    if call.build_home {
        // A formula can request HOME=buildpath. Only the new invocation-private
        // directory is writable as HOME; its contents never enter the keg.
        home = root.join(format!("tool-home-{slot}"));
        std::fs::create_dir(&home)?;
        profile.push_str(&format!("\n(allow file-read* file-write* (subpath {}))\n(deny file-write-setugid)", quote(&home)?));
        file_limit = exe.metadata()?.len().clamp(file_limit, zb_io::extraction::MAX_BOTTLE_FILE_BYTES);
    }
    crate::preparation_sandbox::apply(&CString::new(profile)?)?;
    if super::hex(&super::completion::binary_digest(&exe)?) != call.digest {
        return Err("verified tool digest changed".into());
    }
    for (resource, value) in [(libc::RLIMIT_FSIZE, file_limit), (libc::RLIMIT_CPU, 10)] {
        if unsafe {
            libc::setrlimit(
                resource,
                &libc::rlimit {
                    rlim_cur: value,
                    rlim_max: value,
                },
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
    }
    let mut cmd = Command::new(&exe);
    cmd.env_clear()
        .env("HOME", home)
        .current_dir(&scratch)
        .args(call.args);
    if let Some(shell) = call.shell {
        cmd.env("SHELL", shell);
    }
    for key in call.prefix_env {
        cmd.env(key, &vendor);
    }
    Err(cmd.exec().into())
}

pub(super) type Members = BTreeMap<String, PathBuf>;

// Only the completed build's output trees are candidates. Freeze the matched
// bytes outside both writable sandboxes before the invocation runner sees them.
pub(super) fn snapshot_built(job: &Path, digest: &str, size: u64) -> Result<PathBuf> {
    use std::{fs, io, os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt}};

    if size == 0 || size > zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
        return Err("invalid completion executable size".into());
    }
    let vendor = job.join("vendor");
    for root in ["build-work/prefix", "build-work/tree"] {
        for entry in walkdir::WalkDir::new(job.join(root)).follow_root_links(false) {
            let entry = entry?;
            if !entry.file_type().is_file() || entry.metadata()?.len() != size {
                continue;
            }
            let file = fs::OpenOptions::new().read(true)
                .custom_flags(libc::O_NOFOLLOW_ANY | libc::O_NONBLOCK).open(entry.path())?;
            let info = file.metadata()?;
            if !info.is_file() || info.mode() & 0o111 == 0 || info.nlink() != 1 || info.len() != size {
                continue;
            }
            let directory = tempfile::tempdir_in(&vendor)?;
            let path = directory.path().join(entry.file_name());
            let mut copy = fs::File::create_new(&path)?;
            if io::copy(&mut file.take(size + 1), &mut copy)? != size { continue; }
            drop(copy);
            if super::hex(&super::completion::binary_digest(&path)?) != digest
                || !super::completion::is_native_executable(&path)? {
                continue;
            }
            fs::set_permissions(&path, fs::Permissions::from_mode(0o555))?;
            let member = path.strip_prefix(&vendor)?.to_owned();
            let _ = directory.keep(); // The job owns the snapshot until all shell invocations finish.
            return Ok(member);
        }
    }
    Err("completion executable does not match a native sandbox build output".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, os::unix::fs::symlink};

    #[test]
    fn completion_snapshot_requires_matching_build_output_and_preserves_its_bytes() {
        let temp = tempfile::tempdir().unwrap();
        let job = temp.path().canonicalize().unwrap();
        let prefix = job.join("build-work/prefix");
        let tree = job.join("build-work/tree");
        let vendor = job.join("vendor");
        for dir in [&prefix, &tree, &vendor] { fs::create_dir_all(dir).unwrap(); }
        let external = job.join("unrelated");
        fs::copy(std::env::current_exe().unwrap(), &external).unwrap();
        let digest = super::super::hex(&super::super::completion::binary_digest(&external).unwrap());
        let size = external.metadata().unwrap().len();
        symlink(&external, tree.join("symlink")).unwrap();
        fs::hard_link(&external, tree.join("alias")).unwrap();
        assert!(snapshot_built(&job, &digest, size).is_err());

        let built = prefix.join("tool");
        fs::copy(&external, &built).unwrap();
        assert!(snapshot_built(&job, &"0".repeat(64), size).is_err());
        let snapshot = vendor.join(snapshot_built(&job, &digest, size).unwrap());
        fs::remove_file(&built).unwrap();
        fs::write(&built, b"changed").unwrap();
        assert_eq!(super::super::hex(&super::super::completion::binary_digest(&snapshot).unwrap()), digest);
    }
}
