//! Confinement for the signed preparation worker, before any network/package input.
use std::os::unix::fs::MetadataExt;
use std::{
    ffi::{CStr, CString},
    fs,
    path::Path,
};

static ACTIVE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub(crate) fn active() -> bool {
    ACTIVE.load(std::sync::atomic::Ordering::Acquire)
}

pub fn enter(job: &Path) -> std::io::Result<()> {
    enter_with_network(job, true)
}

pub(crate) fn enter_offline(job: &Path) -> std::io::Result<()> {
    enter_with_network(job, false)
}

fn enter_with_network(job: &Path, network: bool) -> std::io::Result<()> {
    let fail = || std::io::Error::other("invalid isolated preparation identity or job");
    let canonical = job.canonicalize()?;
    let metadata = fs::symlink_metadata(job)?;
    unsafe {
        let account = libc::getpwnam(c"_irnbru_prepare".as_ptr());
        if account.is_null()
            || (*account).pw_uid == 0
            || libc::getuid() != (*account).pw_uid
            || libc::geteuid() != (*account).pw_uid
            || libc::getgid() != (*account).pw_gid
            || libc::getegid() != (*account).pw_gid
        {
            return Err(fail());
        }
    }
    if canonical != job
        || !metadata.is_dir()
        || metadata.uid() != unsafe { libc::getuid() }
        || metadata.mode() & 0o777 != 0o700
    {
        return Err(fail());
    }
    let path = job.to_str().ok_or_else(fail)?;
    if path.contains(['"', '\\']) || path.bytes().any(|b| b < 32) {
        return Err(fail());
    }
    // Signing/relocation temporary files must stay inside the job too.
    unsafe {
        std::env::set_var("TMPDIR", path);
    }
    let package_rules = if job.join("npm-request.json").is_file() {
        let node = Path::new("/opt/bru/opt/node/bin/node").canonicalize()?;
        let version = node.strip_prefix("/opt/bru/pkg/node").ok().and_then(|p| p.parent()?.parent()?.to_str()).ok_or_else(fail)?;
        if version.is_empty() || !version.bytes().all(|b| b.is_ascii_alphanumeric() || b"._+-".contains(&b))
            || node != Path::new("/opt/bru/pkg/node").join(version).join("bin/node") { return Err(fail()); }
        format!(r#"(allow file-read* file-map-executable (subpath "/opt/bru/pkg") (literal "/opt/bru/etc/ca-certificates/cert.pem"))
(allow process-exec (literal "{}"))"#, node.display())
    } else if job.join("cargo-request.json").is_file() {
        let req: crate::cargo_tool::Request = serde_json::from_reader(fs::File::open(job.join("cargo-request.json"))?)?;
        let root = serde_json::to_string(&req.toolchain().map_err(|error| std::io::Error::other(error.to_string()))?)?;
        let mut rules = format!(r#"(allow file-read* file-map-executable (subpath {root}) (literal "/opt/bru/etc/ca-certificates/cert.pem"))
(allow process-exec (subpath {root}))"#);
        if req.binstall && network {
            let binstall = serde_json::to_string(&req.binstall_binary().map_err(|error| std::io::Error::other(error.to_string()))?)?;
            rules.push_str(&format!(r#"
(allow file-read* file-map-executable process-exec (literal {binstall}))"#));
            if req.fallback {
                let shim = serde_json::to_string(&std::env::current_exe()?)?;
                rules.push_str(&format!(r#"
(allow file-read* file-map-executable process-exec (literal {shim}))"#));
            }
        } else if !network && (!req.binstall || req.fallback) {
            rules.push_str(&format!(r#"
(allow file-read* file-map-executable (subpath "/Library/Developer/CommandLineTools"))
(allow process-exec (subpath "/Library/Developer/CommandLineTools/usr/bin") (subpath "/Library/Developer/CommandLineTools/usr/libexec")
    (subpath "{path}/cargo-target") (literal "/usr/bin/cc")
    (literal "/usr/bin/clang") (literal "/usr/bin/xcrun") (literal "/bin/sh"))"#));
        }
        rules
    } else if job.join("uv-request.json").is_file() {
        let binary = Path::new(crate::uv::MANAGER).canonicalize()?;
        if binary != Path::new("/opt/bru/pkg/uv").join(crate::catalog::reviewed_uv_version().map_err(std::io::Error::other)?).join("bin/uv") {
            return Err(std::io::Error::other("Run bru upgrade uv to install the signed manager."));
        }
        format!(r#"(allow file-read* file-map-executable process-exec (literal "{}"))"#, binary.display())
    } else if job.join("go-request.json").is_file() {
        let compiler = Path::new(crate::go::COMPILER).canonicalize()?;
        let parts = compiler.strip_prefix("/opt/bru/pkg/go").map_err(|_| fail())?;
        let version = parts.iter().next().and_then(|p| p.to_str()).ok_or_else(fail)?;
        if !version.bytes().all(|b| b.is_ascii_alphanumeric() || b"._+-".contains(&b))
            || parts != Path::new(version).join("libexec/bin/go") { return Err(fail()); }
        let root = Path::new("/opt/bru/pkg/go").join(version).join("libexec");
        format!(r#"(allow file-read* file-map-executable (subpath "{}") (literal "/opt/bru/etc/ca-certificates/cert.pem"))
(allow process-exec (literal "{}") (subpath "{}"))"#,
            root.display(), compiler.display(), root.join("pkg/tool").display())
    } else if job.join("rustup-request.json").is_file() {
        let binary = Path::new(crate::rustup::MANAGER).canonicalize()?;
        let parts = binary.strip_prefix("/opt/bru/pkg/rustup").map_err(|_| fail())?;
        let version = parts.iter().next().and_then(|p| p.to_str()).ok_or_else(fail)?;
        if !version.bytes().all(|b| b.is_ascii_alphanumeric() || b"._+-".contains(&b))
            || parts != Path::new(version).join("libexec/bin/rustup") { return Err(fail()); }
        format!(r#"(allow file-read* file-map-executable (subpath "/opt/bru/pkg"))
(allow process-exec (literal "{}"))"#, binary.display())
    } else { String::new() };
    let network_rules = if network {
        r#"(allow network-outbound (remote ip "*:443"))
(allow network-outbound (remote udp "*:53"))
(allow network-outbound (literal "/private/var/run/mDNSResponder"))
"#
    } else { "" };
    let profile = CString::new(format!(
        r#"(version 1)
(deny default)
{package_rules}
(allow sysctl-read)
(allow file-read-metadata)
(allow file-read-data (regex #"^/opt/bru/pkg/[-a-z0-9+._@]+/[-a-zA-Z0-9+._@]+/(\.irnbru-receipt\.json$|etc(\.example)?/)"))
(allow file-read* file-map-executable
    (literal "/")
    (subpath "/System") (subpath "/usr") (subpath "/bin") (subpath "/sbin")
    (subpath "/Library/Apple") (subpath "/Library/Developer/CommandLineTools/usr") (subpath "/private/var/db/dyld")
    (subpath "/private/var/select") (subpath "/private/etc")
    (subpath "{path}") (literal "/Library/Keychains/System.keychain")
    (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write* (subpath "{path}") (literal "/dev/null"))
(deny file-write-setugid)
(allow process-fork)
; Reap prestarted interpreters when a formula fails before receiving its reply.
(allow signal (target children))
(allow process-exec (literal "/usr/bin/codesign") (literal "/Library/Developer/CommandLineTools/usr/bin/install_name_tool") (literal "/usr/bin/security") {script_executables})
{network_rules}
(allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo")
    (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent")
    (global-name "com.apple.SecurityServer") (global-name "com.apple.networkd"))
"#, script_executables = crate::preparation::script_exemptions::executable_rules()
    ))
    .map_err(|_| fail())?;
    apply(&profile)?;
    ACTIVE.store(true, std::sync::atomic::Ordering::Release);
    Ok(())
}

pub(crate) fn apply(profile: &CStr) -> std::io::Result<()> {
    unsafe extern "C" {
        fn sandbox_init(
            profile: *const libc::c_char,
            flags: u64,
            error: *mut *mut libc::c_char,
        ) -> i32;
        fn sandbox_free_error(error: *mut libc::c_char);
    }
    unsafe {
        let mut error = std::ptr::null_mut();
        if sandbox_init(profile.as_ptr(), 0, &mut error) != 0 {
            let message = if error.is_null() {
                "sandbox initialization failed".into()
            } else {
                CStr::from_ptr(error).to_string_lossy().into_owned()
            };
            if !error.is_null() {
                sandbox_free_error(error);
            }
            return Err(std::io::Error::other(message));
        }
    }
    Ok(())
}
