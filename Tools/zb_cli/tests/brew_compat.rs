#![cfg(unix)]

use std::fs;
use std::os::unix::{
    fs::{PermissionsExt, symlink},
    process::ExitStatusExt,
};
use std::process::{Command, Output};
use std::sync::{PoisonError, RwLock};

/// A child forked by another test thread keeps any open write descriptor until
/// it execs, and executing that file in the meantime fails with ETXTBSY. Writes
/// to executables take this lock exclusively and spawns share it.
static EXEC: RwLock<()> = RwLock::new(());

fn write_executables<T>(write: impl FnOnce() -> T) -> T {
    let _guard = EXEC.write().unwrap_or_else(PoisonError::into_inner);
    write()
}

fn run(command: &mut Command) -> Output {
    let _guard = EXEC.read().unwrap_or_else(PoisonError::into_inner);
    command.output().unwrap()
}

fn entrypoint() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    write_executables(|| {
        fs::copy(env!("CARGO_BIN_EXE_zb-brew"), dir.path().join("zb-brew")).unwrap()
    });
    symlink("zb-brew", dir.path().join("brew")).unwrap();
    dir
}

#[test]
fn forwards_to_adjacent_zb_and_preserves_arguments_status_and_signal() {
    let dir = entrypoint();
    let zb = dir.path().join("zb");
    write_executables(|| {
        fs::write(&zb, "#!/bin/sh\nprintf '%s\\n' \"$@\"\nif [ \"${TEST_ZB_SIGNAL:-}\" = yes ]; then kill -TERM $$; fi\nexit \"${TEST_ZB_EXIT:-0}\"\n").unwrap()
    });
    fs::set_permissions(&zb, fs::Permissions::from_mode(0o755)).unwrap();
    let brew = dir.path().join("brew");
    let output = run(Command::new(&brew)
        .env("PATH", "")
        .env("TEST_ZB_EXIT", "17")
        .args(["install", "a b", "c", "--no-link"]));
    assert_eq!(output.status.code(), Some(17));
    assert_eq!(output.stdout, b"install\na b\nc\n--no-link\n");
    let output = run(Command::new(&brew).args(["cleanup"]));
    assert!(output.status.success());
    assert_eq!(output.stdout, b"gc\n");
    assert!(String::from_utf8_lossy(&output.stderr).contains("only unreferenced store entries"));
    let output = run(Command::new(&brew)
        .env("TEST_ZB_SIGNAL", "yes")
        .args(["list"]));
    assert_eq!(output.status.signal(), Some(15));
}

#[test]
fn unsupported_commands_and_flags_fail_before_executing_zb() {
    let dir = entrypoint();
    for args in [
        vec!["search", "jq"],
        vec!["services", "list"],
        vec!["install", "--cask", "foo"],
        vec!["list", "--formula"],
        vec!["list", "--cask"],
        vec!["cleanup", "--prune=all"],
    ] {
        let output = run(Command::new(dir.path().join("brew")).args(args));
        assert_eq!(output.status.code(), Some(2));
        assert!(!String::from_utf8_lossy(&output.stderr).contains("cannot execute adjacent zb"));
    }
    for args in [vec!["--help"], vec!["install", "--help"], vec!["--version"]] {
        let output = run(Command::new(dir.path().join("brew")).args(args));
        assert!(output.status.success());
        assert!(String::from_utf8_lossy(&output.stdout).contains("zerobrew"));
    }
    let output = run(Command::new(dir.path().join("brew")).args(["list"]));
    assert_eq!(output.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&output.stderr).contains("reinstall zerobrew"));
}

#[test]
fn removal_does_not_initialize_zerobrew_or_need_the_companion() {
    let dir = tempfile::tempdir().unwrap();
    write_executables(|| fs::copy(env!("CARGO_BIN_EXE_zb"), dir.path().join("zb")).unwrap());
    let root = dir.path().join("unused-root");
    symlink("zb-brew", dir.path().join("brew")).unwrap();
    let output = run(Command::new(dir.path().join("zb"))
        .env("ZEROBREW_ROOT", &root)
        .args(["install-alias", "brew", "--remove"]));
    assert!(output.status.success(), "{:?}", output);
    assert!(!root.exists());
    assert!(fs::symlink_metadata(dir.path().join("brew")).is_err());
    let output = run(Command::new(dir.path().join("zb")).args(["install-alias", "other"]));
    assert_eq!(output.status.code(), Some(2));
}

#[test]
fn migrate_refuses_the_compatibility_entrypoint_before_installing() {
    let dir = entrypoint();
    let root = dir.path().join("root");
    let prefix = dir.path().join("prefix");
    let output = run(Command::new(env!("CARGO_BIN_EXE_zb"))
        .env("HOME", dir.path())
        .env("SHELL", "/bin/sh")
        .env_remove("ZDOTDIR")
        .env("PATH", dir.path())
        .env("ZEROBREW_ROOT", &root)
        .env("ZEROBREW_PREFIX", &prefix)
        .args(["--auto-init", "migrate", "--yes"]));
    assert_eq!(output.status.code(), Some(1));
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("not real Homebrew"),
        "{:?}",
        output
    );
    assert_eq!(fs::read_dir(prefix.join("Cellar")).unwrap().count(), 0);
}
