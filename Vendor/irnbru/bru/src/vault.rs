use crate::manager::Result;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

pub fn installed() -> bool {
    [
        "/Applications/Automic Vault.app",
        "/Applications/AutomicVault.app",
        "/opt/av/bin/av",
        "/usr/local/bin/av",
        "/opt/homebrew/bin/av",
    ]
    .iter()
    .any(|p| Path::new(p).exists())
}

static APPROVAL_PROGRESS: std::sync::Mutex<Option<crate::progress::Progress>> =
    std::sync::Mutex::new(None);

pub fn enforce(
    prefix: &Path,
    args: &[String],
    cwd: &Path,
    progress: &crate::progress::Progress,
) -> Result<()> {
    let state = prefix.join(".state");
    let disabled = state.join("av-disabled");
    if let Some(md) = match fs::symlink_metadata(&disabled) {
        Ok(md) => Some(md),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    } {
        if !md.is_file() || md.uid() != 0 || md.mode() & 0o022 != 0 {
            return Err("invalid AV recovery marker; it must be root-owned and protected".into());
        }
        return Ok(());
    }
    let required = state.join("av-required");
    if installed() && !required.exists() {
        use std::io::Write;
        let mut flag = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&required)?;
        flag.write_all(b"Automic Vault approval required\n")?;
        flag.sync_all()?;
    }
    match fs::symlink_metadata(&required) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e.into()),
        Ok(md) if !md.is_file() => return Err("invalid AV enforcement marker".into()),
        _ => (),
    }
    *APPROVAL_PROGRESS.lock().unwrap() = Some(progress.clone());
    let result = authorize(args, cwd);
    // Synchronize with the event handler before returning to the next phase.
    *APPROVAL_PROGRESS.lock().unwrap() = None;
    result.map_err(|e| format!("{e}\nAV enforcement remains enabled. See docs/local-install.md for administrative recovery.").into())
}

#[cfg(target_os = "macos")]
fn authorize(args: &[String], cwd: &Path) -> std::result::Result<(), String> {
    unsafe extern "C" {
        fn bru_vault_authorize(
            cwd: *const libc::c_char,
            args: *const *const libc::c_char,
            count: usize,
            error: *mut libc::c_char,
            capacity: usize,
        ) -> i32;
    }
    let cwd = crate::identity::cstring(cwd.to_str().ok_or("working directory is not UTF-8")?)?;
    let strings = args
        .iter()
        .map(|s| crate::identity::cstring(s))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let pointers: Vec<_> = strings.iter().map(|s| s.as_ptr()).collect();
    let mut error = [0 as libc::c_char; 1024];
    unsafe {
        if bru_vault_authorize(
            cwd.as_ptr(),
            pointers.as_ptr(),
            pointers.len(),
            error.as_mut_ptr(),
            error.len(),
        ) != 0
        {
            return Err(std::ffi::CStr::from_ptr(error.as_ptr())
                .to_string_lossy()
                .into_owned());
        }
    }
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn authorize(_: &[String], _: &Path) -> std::result::Result<(), String> {
    Err("AV requires macOS".into())
}

// Called by XPC's event handler; no borrowed Rust context crosses its lifetime.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
extern "C" fn bru_vault_approval_required() {
    if let Some(progress) = APPROVAL_PROGRESS.lock().unwrap().as_ref() {
        progress.phase("human approval required".into());
    }
}
