//! Persistent flock inode: never unlink this file, even when the holder exits.
use std::{fs::File, io, os::fd::AsRawFd, os::unix::fs::OpenOptionsExt, path::Path};

pub fn exclusive(path: &Path) -> io::Result<File> {
    exclusive_with_wait(path, || {
        eprintln!("Waiting for another bru operation to finish")
    })
}
pub fn exclusive_with_wait(path: &Path, waiting: impl FnOnce()) -> io::Result<File> {
    crate::cancel::check()?;
    let file = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)?;
    if !file.metadata()?.is_file() {
        return Err(io::Error::other("lock is not a regular file"));
    }
    if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
        return Ok(file);
    }
    let error = io::Error::last_os_error();
    if error.kind() != io::ErrorKind::WouldBlock && error.kind() != io::ErrorKind::Interrupted {
        return Err(error);
    }
    waiting();
    loop {
        crate::cancel::check()?;
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) } == 0 {
            return Ok(file);
        }
        let error = io::Error::last_os_error();
        if error.kind() != io::ErrorKind::Interrupted {
            return Err(error);
        }
    }
}

/// Installation helpers retain the same lock if the parent is forcibly killed.
/// Keep this descriptor scoped to installation, never to user/service execution.
pub fn inherit(file: &File) -> io::Result<File> {
    use std::os::fd::FromRawFd;
    let fd = unsafe { libc::dup(file.as_raw_fd()) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_fd(fd) })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::{MetadataExt, symlink};
    use std::{
        process::{Command, Stdio},
        thread,
        time::{Duration, Instant},
    };

    // Subprocess fixture: no environment variable means an ordinary no-op test.
    #[test]
    fn child_lock_holder() {
        let Some(root) = std::env::var_os("BRU_TEST_LOCK_ROOT") else {
            return;
        };
        let root = std::path::PathBuf::from(root);
        let label = std::env::var("BRU_TEST_LOCK_LABEL").unwrap();
        std::fs::write(root.join(format!("{label}.started")), b"").unwrap();
        let _guard = exclusive(&root.join("lock")).unwrap();
        std::fs::write(root.join(format!("{label}.locked")), b"").unwrap();
        use std::io::Read;
        let _ = std::io::stdin().read(&mut [0u8]);
    }
    fn wait_for(path: &Path) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !path.exists() {
            assert!(
                Instant::now() < deadline,
                "timed out waiting for {}",
                path.display()
            );
            thread::sleep(Duration::from_millis(10));
        }
    }
    #[test]
    fn flock_serializes_processes_and_death_releases_same_inode() {
        let root = tempfile::tempdir().unwrap();
        let spawn = |label: &str| {
            Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "locking::tests::child_lock_holder",
                    "--nocapture",
                ])
                .env("BRU_TEST_LOCK_ROOT", root.path())
                .env("BRU_TEST_LOCK_LABEL", label)
                .stdin(Stdio::piped())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .unwrap()
        };
        let mut first = spawn("first");
        wait_for(&root.path().join("first.locked"));
        let inode = root.path().join("lock").metadata().unwrap().ino();
        let mut second = spawn("second");
        wait_for(&root.path().join("second.started"));
        thread::sleep(Duration::from_millis(100));
        assert!(!root.path().join("second.locked").exists());
        first.kill().unwrap();
        first.wait().unwrap();
        wait_for(&root.path().join("second.locked"));
        assert_eq!(inode, root.path().join("lock").metadata().unwrap().ino());
        drop(second.stdin.take());
        assert!(second.wait().unwrap().success());
        assert!(exclusive(&root.path().join("lock")).is_ok());
    }
    #[test]
    fn refuses_symlink_lock() {
        let root = tempfile::tempdir().unwrap();
        std::fs::write(root.path().join("target"), b"keep").unwrap();
        symlink("target", root.path().join("lock")).unwrap();
        assert!(exclusive(&root.path().join("lock")).is_err());
        assert_eq!(std::fs::read(root.path().join("target")).unwrap(), b"keep");
    }
}
