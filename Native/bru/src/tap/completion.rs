//! Prestarted, single-use sandboxed vendor invocation.
use crate::Result;
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{Read, Seek, Write},
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};
pub(super) const SHELLS: [&str; 3] = ["bash", "zsh", "fish"];

pub(super) struct Runner {
    child: Child,
    output: File,
    diagnostic: File,
}

impl Drop for Runner {
    fn drop(&mut self) {
        drop(self.child.stdin.take());
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

// A bare compression stream carries no Unix mode. Inspect its verified bytes
// before Ruby can rename or chmod the installed copy.
pub(super) fn is_native_executable(path: &Path) -> Result<bool> {
    let mut file = File::open(path)?;
    if file.metadata()?.len() < 4 {
        return Ok(false);
    }
    let mut magic = [0; 4];
    file.read_exact(&mut magic)?;
    Ok(zb_io::extraction::patch::macos::is_standalone_executable(&mut file, &magic)?)
}

pub(super) fn binary_digest(exe: &Path) -> Result<[u8; 32]> {
    let mut digest = Sha256::new();
    let mut file = File::open(exe)?;
    let mut buf = [0; 65536];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        digest.update(&buf[..n]);
    }
    Ok(digest.finalize().into())
}

impl Runner {
    pub(super) fn invocation(job: &Path, slot: &str) -> Result<Self> {
        let output = tempfile::tempfile_in(job)?;
        let diagnostic = tempfile::tempfile_in(job)?;
        let child = Command::new(std::env::current_exe()?)
            .arg("--tap-invocation")
            .arg(job)
            .arg(slot)
            .current_dir("/")
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(output.try_clone()?)
            .stderr(diagnostic.try_clone()?)
            .spawn()?;
        Ok(Self {
            child,
            output,
            diagnostic,
        })
    }

    pub(super) fn run(&mut self, shell: &str, trigger: &[u8]) -> Result<&mut File> {
        self.child
            .stdin
            .take()
            .ok_or("missing completion pipe")?
            .write_all(trigger)?;
        let deadline = Instant::now() + Duration::from_secs(20);
        loop {
            crate::cancel::check()?;
            let status = self.child.try_wait()?;
            if self.output.metadata()?.len() > 8 << 20 || self.diagnostic.metadata()?.len() > 8 << 20 {
                return Err("completion output exceeds 8 MiB".into());
            }
            if let Some(status) = status {
                if !status.success() {
                    self.diagnostic.rewind()?;
                    let mut message = Vec::new();
                    Read::by_ref(&mut self.diagnostic)
                        .take(2048)
                        .read_to_end(&mut message)?;
                    return Err(format!(
                        "{shell} invocation failed ({status}): {}",
                        String::from_utf8_lossy(&message).trim()
                    )
                    .into());
                }
                break;
            }
            if Instant::now() >= deadline {
                return Err(format!("{shell} completion timed out").into());
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        self.output.rewind()?;
        Ok(&mut self.output)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn native_completion_tool_does_not_need_an_archive_exec_bit() {
        let mut member = tempfile::NamedTempFile::new().unwrap();
        std::fs::copy("/usr/bin/true", member.path()).unwrap();
        std::fs::set_permissions(member.path(), std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(is_native_executable(member.path()).unwrap());

        for data in [b"".as_slice(), b"ordinary data", b"\xcf\xfa\xed\xfe"] {
            member.as_file_mut().set_len(0).unwrap();
            member.as_file_mut().rewind().unwrap();
            member.write_all(data).unwrap();
            assert!(!is_native_executable(member.path()).unwrap());
        }
    }
}
