use std::io;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// Paths must already exist. The caller must retain exclusive control of the
/// prefix while children run; canonicalization alone is not a race defence.
pub struct HookSandbox {
    prefix: PathBuf,
    keg: PathBuf,
    scratch: PathBuf,
    profile: String,
}

impl HookSandbox {
    pub fn new(prefix: &Path, keg: &Path, scratch: &Path) -> io::Result<Self> {
        let prefix = prefix.canonicalize()?;
        let keg = keg.canonicalize()?;
        let scratch = scratch.canonicalize()?;
        if !prefix.is_dir() || !keg.is_dir() || !scratch.is_dir() {
            return Err(invalid("sandbox roots must be existing directories"));
        }
        let cellar = prefix.join("pkg");
        let relative = keg
            .strip_prefix(&cellar)
            .map_err(|_| invalid("keg must be inside the prefix's pkg"))?;
        if relative.components().count() != 2 {
            return Err(invalid("keg must be a single package version"));
        }
        let temp = prefix.join("tmp");
        if !scratch.starts_with(&temp) || scratch == temp {
            return Err(invalid(
                "scratch must be a private directory inside prefix/tmp",
            ));
        }

        let profile = format!(
            r#"(version 1)
(deny default)
(allow process-fork)
(allow process-exec)
(allow sysctl-read)
(allow file-read-metadata)
(allow file-read* file-map-executable
    (literal "/") (subpath "/private/var/select")
    (subpath "/System") (subpath "/Library")
    (subpath "/usr") (subpath "/bin") (subpath "/sbin")
    (subpath "/private/etc") (subpath "/private/var/db/dyld")
    (subpath {prefix})
    (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write-data file-write-create file-write-unlink file-write-times file-write-xattr
    (subpath {keg}) (subpath {scratch}) (literal "/dev/null"))
(deny file-write-setugid (subpath {keg}) (subpath {scratch}))
(deny network*)
(deny process-exec (literal {entrypoint}) (literal {executable}))
"#,
            prefix = quoted(&prefix)?,
            keg = quoted(&keg)?,
            scratch = quoted(&scratch)?,
            entrypoint = quoted(&prefix.join("bin/bru"))?,
            executable = quoted(&prefix.join("libexec/bru"))?,
        );
        Ok(Self {
            prefix,
            keg,
            scratch,
            profile,
        })
    }

    /// Only the parent resolving the official core API may select this exception.
    /// Untrusted hooks must use `new`, which grants no shared-prefix writes.
    pub fn for_official_core(prefix: &Path, keg: &Path, scratch: &Path) -> io::Result<Self> {
        let mut sandbox = Self::new(prefix, keg, scratch)?;
        let etc = sandbox.prefix.join("etc");
        let metadata = std::fs::symlink_metadata(&etc)?;
        if !metadata.is_dir() || etc.canonicalize()? != etc {
            return Err(invalid(
                "core etc write root must be a real directory inside the prefix",
            ));
        }
        sandbox.profile.push_str(&format!(
            "(allow file-write-data file-write-create file-write-unlink file-write-times file-write-xattr (subpath {}))\n",
            quoted(&etc)?
        ));
        let package = sandbox
            .keg
            .parent()
            .and_then(Path::file_name)
            .and_then(|name| name.to_str());
        let directories: &[&str] = match package {
            Some("glib") => &["lib", "lib/gio", "lib/gio/modules"],
            Some("gnupg") => &["var", "var/run"],
            _ => &[],
        };
        // These hooks only need mkdir_p, not write access to directory contents.
        for (index, relative) in directories.iter().enumerate() {
            let path = sandbox.prefix.join(relative);
            match std::fs::symlink_metadata(&path) {
                Ok(metadata) if metadata.is_dir() && path.canonicalize()? == path => (),
                Err(error) if error.kind() == io::ErrorKind::NotFound && index != 0 => {}
                _ => return Err(invalid("shared hook directories must not be redirected")),
            }
            if index != 0 {
                sandbox.profile.push_str(&format!(
                    "(allow file-write-create (literal {}))\n",
                    quoted(&path)?
                ));
            }
        }
        Ok(sandbox)
    }

    pub fn profile(&self) -> &str {
        &self.profile
    }

    /// Permanently confine a dedicated worker, before processing package code.
    pub fn enter(&self) -> io::Result<()> {
        #[cfg(target_os = "macos")]
        unsafe {
            unsafe extern "C" {
                fn sandbox_init(
                    profile: *const libc::c_char,
                    flags: u64,
                    error: *mut *mut libc::c_char,
                ) -> i32;
                fn sandbox_free_error(error: *mut libc::c_char);
            }
            let profile = std::ffi::CString::new(self.profile.as_str())
                .map_err(|_| invalid("invalid profile"))?;
            let mut error = std::ptr::null_mut();
            if sandbox_init(profile.as_ptr(), 0, &mut error) != 0 {
                let message = if error.is_null() {
                    "sandbox initialization failed".into()
                } else {
                    std::ffi::CStr::from_ptr(error)
                        .to_string_lossy()
                        .into_owned()
                };
                if !error.is_null() {
                    sandbox_free_error(error);
                }
                return Err(io::Error::other(message));
            }
            Ok(())
        }
        #[cfg(not(target_os = "macos"))]
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "macOS is required",
        ))
    }

    /// No shell, inherited environment, inherited stdin, or unsandboxed fallback.
    pub fn command(&self, program: &Path) -> io::Result<Command> {
        if !cfg!(target_os = "macos") {
            return Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "hook sandbox requires macOS",
            ));
        }
        if !program.is_absolute() {
            return Err(invalid("hook executable must be an absolute path"));
        }
        let mut command = Command::new("/usr/bin/sandbox-exec");
        command.args(["-p", &self.profile, "--"]).arg(program);
        command
            .env_clear()
            .env(
                "PATH",
                format!(
                    "{}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                    self.prefix.display()
                ),
            )
            .env("HOME", &self.scratch)
            .env("TMPDIR", &self.scratch)
            .env("XDG_CACHE_HOME", &self.scratch)
            .env("LANG", "C")
            .current_dir(&self.keg)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        Ok(command)
    }
}

fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, message)
}

fn quoted(path: &Path) -> io::Result<String> {
    let value = path
        .to_str()
        .ok_or_else(|| invalid("sandbox path is not UTF-8"))?;
    if value.chars().any(char::is_control) {
        return Err(invalid("sandbox path contains control characters"));
    }
    Ok(format!(
        "\"{}\"",
        value.replace('\\', "\\\\").replace('"', "\\\"")
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn rejects_broad_and_escaped_write_roots() {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path().join("prefix");
        let keg = prefix.join("pkg/jq/1");
        let scratch = prefix.join("tmp/job");
        fs::create_dir_all(&keg).unwrap();
        fs::create_dir_all(&scratch).unwrap();
        assert!(HookSandbox::new(&prefix, &keg, &scratch).is_ok());
        assert!(HookSandbox::new(&prefix, &prefix.join("pkg"), &scratch).is_err());
        assert!(HookSandbox::new(&prefix, &keg, &prefix).is_err());
        assert!(HookSandbox::new(&prefix, &keg, root.path()).is_err());
        std::os::unix::fs::symlink(root.path(), prefix.join("pkg/escape")).unwrap();
        assert!(HookSandbox::new(&prefix, &prefix.join("pkg/escape"), &scratch).is_err());
    }

    #[test]
    fn quotes_profile_parameters_without_code_injection() {
        assert_eq!(quoted(Path::new("/a/\"b\\c")).unwrap(), "\"/a/\\\"b\\\\c\"");
        assert!(quoted(Path::new("/a\n(allow default)")).is_err());
    }
}
