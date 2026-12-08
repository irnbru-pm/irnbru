//! Derived from Homebrew's `Library/Homebrew/install_steps.rb` and
//! `install_steps/formula_actions.rb` (https://github.com/Homebrew/brew).
//! Copyright (c) 2009-present, Homebrew contributors. BSD 2-Clause License,
//! see the Homebrew notice in the root LICENSE.
//!
//! `configure_clang_system`: tell Homebrew's clang where the macOS SDK is.
//!
//! llvm's keg ships a clang that knows nothing about the system it runs on.
//! Homebrew writes one config file per target triple under `etc/clang`,
//! each holding an `-isysroot` pointing at the Command Line Tools SDK, and
//! clang picks the one matching its default target. Nothing to do on Linux.

#[cfg(target_os = "macos")]
use std::ffi::CStr;
use std::path::Path;

use super::StepError;

#[cfg(target_os = "macos")]
const CLT_SDKS: &str = "/Library/Developer/CommandLineTools/SDKs";

#[cfg(not(target_os = "macos"))]
pub(super) fn configure_clang_system(_config_dir: &Path) -> Result<(), StepError> {
    Ok(())
}

#[cfg(target_os = "macos")]
pub(super) fn configure_clang_system(config_dir: &Path) -> Result<(), StepError> {
    let macos = macos_version()?;
    let kernel = kernel_major()?;
    write_config_files(
        config_dir,
        &macos,
        &kernel,
        super::template::arch(),
    )
}

/// The macOS version the way Homebrew names it: the major alone from Big
/// Sur on (`26`), `10.x` before.
#[cfg(target_os = "macos")]
fn macos_version() -> Result<String, StepError> {
    version_major(c"kern.osproductversion")
}

/// The Darwin kernel major, `25` for macOS 26.
#[cfg(target_os = "macos")]
fn kernel_major() -> Result<String, StepError> {
    version_major(c"kern.osrelease")
}

#[cfg(target_os = "macos")]
fn version_major(key: &CStr) -> Result<String, StepError> {
    // Read the host version without launching a command in the preparation sandbox.
    let mut buffer = [0u8; 64];
    let mut length = buffer.len();
    if unsafe {
        libc::sysctlbyname(
            key.as_ptr(),
            buffer.as_mut_ptr().cast(),
            &mut length,
            std::ptr::null_mut(),
            0,
        )
    } != 0
    {
        return Err(StepError::io(key.to_string_lossy())(
            std::io::Error::last_os_error(),
        ));
    }
    let major = buffer
        .get(..length)
        .and_then(|bytes| CStr::from_bytes_with_nul(bytes).ok())
        .and_then(|version| version.to_str().ok())
        .and_then(|version| version.split('.').next())
        .and_then(|major| major.parse::<u32>().ok());
    major
        .map(|value| value.to_string())
        .ok_or_else(|| StepError::Failed(format!("invalid value for {}", key.to_string_lossy())))
}

#[cfg(target_os = "macos")]
fn write_config_files(
    config_dir: &Path,
    macos: &str,
    kernel: &str,
    arch: &str,
) -> Result<(), StepError> {
    let mut arches = vec!["arm64", "x86_64", "aarch64"];
    if !arches.contains(&arch) {
        arches.push(arch);
    }
    let systems = [("darwin", kernel), ("macosx", macos)];
    let files: Vec<_> = systems
        .iter()
        .flat_map(|(system, version)| {
            arches
                .iter()
                .map(move |arch| config_dir.join(format!("{arch}-apple-{system}{version}.cfg")))
        })
        .collect();
    if files.iter().all(|file| file.exists()) {
        return Ok(());
    }

    std::fs::create_dir_all(config_dir).map_err(StepError::io("creating etc/clang"))?;
    let content = format!("-isysroot {CLT_SDKS}/MacOSX{macos}.sdk\n");
    for file in &files {
        super::steps::write_atomically(file, content.as_bytes())?;
    }
    Ok(())
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use tempfile::TempDir;

    #[test]
    fn writes_one_file_per_triple() {
        let tmp = TempDir::new().unwrap();
        let dir = tmp.path().join("etc/clang");
        write_config_files(&dir, "26", "25", "arm64").unwrap();
        let mut names: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        assert_eq!(
            names,
            [
                "aarch64-apple-darwin25.cfg",
                "aarch64-apple-macosx26.cfg",
                "arm64-apple-darwin25.cfg",
                "arm64-apple-macosx26.cfg",
                "x86_64-apple-darwin25.cfg",
                "x86_64-apple-macosx26.cfg",
            ]
        );
        assert_eq!(
            std::fs::read_to_string(dir.join("arm64-apple-macosx26.cfg")).unwrap(),
            "-isysroot /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk\n"
        );
    }

    #[test]
    fn existing_files_are_left_alone() {
        let tmp = TempDir::new().unwrap();
        let dir = tmp.path().join("etc/clang");
        write_config_files(&dir, "26", "25", "arm64").unwrap();
        let file = dir.join("arm64-apple-macosx26.cfg");
        std::fs::write(&file, "custom\n").unwrap();
        write_config_files(&dir, "26", "25", "arm64").unwrap();
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "custom\n");
    }

    #[test]
    fn kernel_and_macos_versions_are_numbers() {
        assert!(kernel_major().unwrap().parse::<u32>().is_ok());
        assert!(macos_version().unwrap().parse::<u32>().is_ok());
    }
}
