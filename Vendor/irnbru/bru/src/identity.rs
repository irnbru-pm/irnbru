use std::ffi::{CStr, CString};
use std::io;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Clone, Debug)]
pub struct Caller {
    pub uid: u32,
    pub gid: u32,
    pub home: PathBuf,
    pub name: String,
    pub administrator: bool,
}

impl Caller {
    pub fn capture() -> Result<Self, String> {
        if !cfg!(target_os = "macos") {
            return Err("bru requires macOS".into());
        }
        unsafe {
            let uid = libc::getuid();
            if uid == 0 || libc::geteuid() == 0 {
                return Err("bru refuses to run as root; run without sudo".into());
            }
            let pw = libc::getpwuid(uid);
            if pw.is_null() {
                return Err("cannot identify invoking user".into());
            }
            let caller = Self {
                uid,
                gid: (*pw).pw_gid,
                home: PathBuf::from(CStr::from_ptr((*pw).pw_dir).to_string_lossy().into_owned()),
                name: CStr::from_ptr((*pw).pw_name).to_string_lossy().into_owned(),
                administrator: is_administrator(uid)?,
            };
            if !caller.home.is_absolute() {
                return Err("invoking user has no absolute home directory".into());
            }
            Ok(caller)
        }
    }

    pub fn require_admin(&self) -> Result<(), String> {
        if self.administrator {
            Ok(())
        } else {
            Err("modifications require a macOS administrator".into())
        }
    }

    /// Child-only identity change: never drop the parent's package identity.
    pub fn as_user(&self, command: &mut Command) {
        child_identity(command, self.uid, self.gid);
        command
            .env("HOME", &self.home)
            .env("USER", &self.name)
            .env("LOGNAME", &self.name);
    }
}

#[cfg(target_os = "macos")]
fn is_administrator(uid: u32) -> Result<bool, String> {
    unsafe extern "C" {
        fn mbr_uid_to_uuid(uid: u32, uuid: *mut u8) -> i32;
        fn mbr_gid_to_uuid(gid: u32, uuid: *mut u8) -> i32;
        fn mbr_check_membership(user: *const u8, group: *const u8, member: *mut i32) -> i32;
    }
    unsafe {
        let group = libc::getgrnam(c"admin".as_ptr());
        if group.is_null() {
            return Err("macOS admin group is missing".into());
        }
        let mut user_uuid = [0u8; 16];
        let mut group_uuid = [0u8; 16];
        let mut member = 0;
        if mbr_uid_to_uuid(uid, user_uuid.as_mut_ptr()) != 0
            || mbr_gid_to_uuid((*group).gr_gid, group_uuid.as_mut_ptr()) != 0
            || mbr_check_membership(user_uuid.as_ptr(), group_uuid.as_ptr(), &mut member) != 0
        {
            return Err("cannot verify macOS administrator membership".into());
        }
        Ok(member != 0)
    }
}

#[cfg(not(target_os = "macos"))]
fn is_administrator(_: u32) -> Result<bool, String> {
    Ok(false)
}

pub fn package_identity() -> Result<(u32, u32), String> {
    unsafe {
        let pw = libc::getpwnam(c"irnbru".as_ptr());
        if pw.is_null() {
            return Err("irnbru account is missing; run ./scripts/install.sh".into());
        }
        let uid = (*pw).pw_uid;
        let group = libc::getgrnam(c"irnbru".as_ptr());
        if group.is_null() || uid == 0 || (*group).gr_gid == 0 {
            return Err("invalid irnbru account/group".into());
        }
        Ok((uid, (*group).gr_gid))
    }
}

pub fn require_installed() -> Result<(), String> {
    let (uid, gid) = package_identity()?;
    unsafe {
        if libc::geteuid() != uid || libc::getegid() != gid {
            return Err(
                "use the installed /opt/bru/bin/bru; run ./scripts/install.sh first".into(),
            );
        }
    }
    for path in ["/opt", "/opt/bru", "/opt/bru/libexec"] {
        protected_directory(Path::new(path), 0)?;
    }
    for name in [
        "pkg",
        "opt",
        "bin",
        "sbin",
        "lib",
        "share",
        "include",
        "etc",
        "var",
        "var/cache",
        "var/cache/bru",
        "tmp",
        ".state",
    ] {
        protected_directory(&Path::new(crate::PREFIX).join(name), uid)?;
    }
    Ok(())
}

pub fn protected_directory(path: &Path, owner: u32) -> Result<(), String> {
    let md = std::fs::symlink_metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let path_string =
        CString::new(path.as_os_str().as_encoded_bytes()).map_err(|_| "invalid path")?;
    // access(2) checks the real invoking identity, including ACL grants.
    let caller_can_write = unsafe { libc::access(path_string.as_ptr(), libc::W_OK) == 0 };
    if !md.is_dir() || md.uid() != owner || md.mode() & 0o022 != 0 || caller_can_write {
        return Err(format!(
            "{} must be a non-symlink directory owned by uid {owner}, not group/world writable or writable by the invoking user",
            path.display()
        ));
    }
    Ok(())
}

pub fn child_identity(command: &mut Command, uid: u32, gid: u32) {
    unsafe {
        command.pre_exec(move || {
            if libc::setregid(gid, gid) != 0 || libc::setreuid(uid, uid) != 0 {
                return Err(io::Error::last_os_error());
            }
            if libc::getuid() != uid
                || libc::geteuid() != uid
                || libc::getgid() != gid
                || libc::getegid() != gid
            {
                return Err(io::Error::other("child identity transition failed"));
            }
            Ok(())
        });
    }
}

/// Call once, before starting threads or invoking any upstream code.
pub fn sanitize_environment() {
    let keys: Vec<_> = std::env::vars_os().map(|(key, _)| key).collect();
    unsafe {
        for key in keys {
            std::env::remove_var(key);
        }
        std::env::set_var("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");
        std::env::set_var("HOME", "/var/empty");
        std::env::set_var("LANG", "C");
        libc::umask(0o022);
        for fd in 3..libc::getdtablesize() {
            libc::close(fd);
        }
    }
}

pub fn clean_command(program: &str) -> Command {
    let mut command = Command::new(program);
    command
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("LANG", "C");
    command
}

pub fn cstring(value: &str) -> Result<CString, String> {
    CString::new(value).map_err(|_| "NUL in protocol field".into())
}
