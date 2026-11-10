#![cfg(target_os = "macos")]

use bru::sandbox::HookSandbox;
use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::Path;

#[test]
fn real_sandbox_confines_descendants_and_symlinks() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().join("prefix");
    let keg = prefix.join("pkg/test/1");
    let scratch = prefix.join("tmp/job");
    let sibling = prefix.join("pkg/other/1");
    let state = prefix.join("var/bru");
    for path in [&keg, &scratch, &sibling, &state, &prefix.join("bin")] {
        fs::create_dir_all(path).unwrap();
    }
    let protected = state.join("av-required");
    fs::write(&protected, "enabled").unwrap();
    let external = root.path().join("outside");
    fs::write(&external, "unchanged").unwrap();
    symlink(&external, keg.join("escape")).unwrap();
    let executable = prefix.join("bin/bru");
    fs::write(&executable, "#!/bin/sh\nexit 0\n").unwrap();
    fs::set_permissions(&executable, fs::Permissions::from_mode(0o755)).unwrap();
    let sandbox = HookSandbox::new(&prefix, &keg, &scratch).unwrap();

    let output = sandbox
        .command(Path::new("/bin/sh"))
        .unwrap()
        .args([
            "-c",
            r#"
set -eu
printf ok > local
printf ok > "$TMPDIR/temporary"
test "$HOME" = "$TMPDIR"
test "${IB_SECRET_SENTINEL-unset}" = unset
if /bin/sh -c 'echo bad > "$1"' sh "$1"; then exit 11; fi
if /bin/sh -c 'echo bad > "$1"' sh "$2"; then exit 12; fi
if /bin/sh -c 'echo bad > "$1"' sh "$3"; then exit 13; fi
if /bin/sh -c 'echo bad > escape'; then exit 14; fi
if /bin/rm "$3"; then exit 15; fi
if "$4"; then exit 16; fi
if /bin/chmod u+s local; then exit 17; fi
if /bin/cat "$1"; then exit 18; fi
if /bin/ln "$1" hardlink; then
    if /bin/sh -c 'echo bad > hardlink'; then exit 19; fi
fi
"#,
            "probe",
        ])
        .arg(&external)
        .arg(sibling.join("new"))
        .arg(&protected)
        .arg(&executable)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "status={} stdout={} stderr={}",
        output.status,
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(fs::read_to_string(&external).unwrap(), "unchanged");
    assert_eq!(fs::read_to_string(&protected).unwrap(), "enabled");
    assert_eq!(fs::read_to_string(keg.join("local")).unwrap(), "ok");
    assert_eq!(fs::read_to_string(scratch.join("temporary")).unwrap(), "ok");
    assert!(!sibling.join("new").exists());
}

#[test]
fn real_sandbox_blocks_network_connections() {
    use std::net::TcpListener;
    let server = TcpListener::bind("127.0.0.1:0").unwrap();
    let root = tempfile::tempdir().unwrap();
    let keg = root.path().join("pkg/test/1");
    let scratch = root.path().join("tmp/job");
    fs::create_dir_all(&keg).unwrap();
    fs::create_dir_all(&scratch).unwrap();
    let sandbox = HookSandbox::new(root.path(), &keg, &scratch).unwrap();
    let startup = sandbox
        .command(Path::new("/usr/bin/curl"))
        .unwrap()
        .arg("--version")
        .output()
        .unwrap();
    assert!(
        startup.status.success(),
        "curl must start for a meaningful network test: {}",
        String::from_utf8_lossy(&startup.stderr)
    );
    let output = sandbox
        .command(Path::new("/usr/bin/curl"))
        .unwrap()
        .args([
            "--noproxy",
            "*",
            "--connect-timeout",
            "2",
            "--max-time",
            "2",
        ])
        .arg(format!("http://{}/", server.local_addr().unwrap()))
        .output()
        .unwrap();
    assert_eq!(
        output.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    server.set_nonblocking(true).unwrap();
    assert_eq!(
        server.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
}

#[test]
fn only_official_core_can_edit_shared_etc() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().join("prefix");
    let keg = prefix.join("pkg/test/1");
    let scratch = prefix.join("tmp/job");
    let etc = prefix.join("etc");
    for path in [
        &keg,
        &scratch,
        &etc,
        &prefix.join("lib"),
        &prefix.join(".state"),
    ] {
        fs::create_dir_all(path).unwrap();
    }
    fs::write(prefix.join(".state/av-required"), "protected").unwrap();
    symlink(prefix.join(".state/av-required"), etc.join("escape")).unwrap();
    for trusted in [false, true] {
        let sandbox = if trusted {
            HookSandbox::for_official_core(&prefix, &keg, &scratch).unwrap()
        } else {
            HookSandbox::new(&prefix, &keg, &scratch).unwrap()
        };
        let output = sandbox
            .command(Path::new("/bin/sh"))
            .unwrap()
            .args([
                "-c",
                r#"
set -eu
if printf config > "$1/app.conf"; then test "$3" = yes; else test "$3" = no; fi
if printf bad > "$2/lib/foreign"; then exit 21; fi
if printf bad > "$1/escape"; then exit 22; fi
if /bin/chmod u+s "$1/app.conf"; then exit 23; fi
if test "$3" = yes; then
    mv "$1/app.conf" "$1/renamed.conf"
    rm "$1/renamed.conf"
fi
"#,
                "probe",
            ])
            .arg(&etc)
            .arg(&prefix)
            .arg(if trusted { "yes" } else { "no" })
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
    }
    assert_eq!(
        fs::read_to_string(prefix.join(".state/av-required")).unwrap(),
        "protected"
    );
    assert!(!prefix.join("lib/foreign").exists());
    fs::remove_file(etc.join("escape")).unwrap();
    fs::remove_dir(&etc).unwrap();
    symlink(root.path(), &etc).unwrap();
    assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_err());
}

#[test]
fn only_official_glib_can_create_gio_directories() {
    for (name, trusted, allowed) in [
        ("glib", true, true),
        ("other", true, false),
        ("glib", false, false),
    ] {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path().join("prefix");
        let keg = prefix.join(format!("pkg/{name}/1"));
        let scratch = prefix.join("tmp/job");
        for path in [&keg, &scratch, &prefix.join("etc"), &prefix.join("lib")] {
            fs::create_dir_all(path).unwrap();
        }
        let sandbox = if trusted {
            HookSandbox::for_official_core(&prefix, &keg, &scratch).unwrap()
        } else {
            HookSandbox::new(&prefix, &keg, &scratch).unwrap()
        };
        let output = sandbox
            .command(Path::new("/bin/sh"))
            .unwrap()
            .args([
                "-c",
                r#"
set -eu
if /bin/mkdir -p "$1/lib/gio/modules"; then test "$2" = yes; else test "$2" = no; fi
if printf bad > "$1/lib/foreign"; then exit 21; fi
if printf bad > "$1/lib/gio/modules/foreign"; then exit 22; fi
"#,
                "probe",
            ])
            .arg(&prefix)
            .arg(if allowed { "yes" } else { "no" })
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert_eq!(prefix.join("lib/gio/modules").is_dir(), allowed);
        if allowed {
            // Reject redirected roots, even when the destination is otherwise writable.
            fs::remove_dir(prefix.join("lib/gio/modules")).unwrap();
            symlink(&scratch, prefix.join("lib/gio/modules")).unwrap();
            assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_err());
            fs::remove_file(prefix.join("lib/gio/modules")).unwrap();
            fs::remove_dir(prefix.join("lib/gio")).unwrap();
            symlink(&scratch, prefix.join("lib/gio")).unwrap();
            assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_err());
        }
    }
}

#[test]
fn only_official_gnupg_can_create_var_run() {
    for (name, trusted, allowed) in [
        ("gnupg", true, true),
        ("other", true, false),
        ("gnupg", false, false),
    ] {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path().join("prefix");
        let keg = prefix.join(format!("pkg/{name}/1"));
        let scratch = prefix.join("tmp/job");
        for path in [&keg, &scratch, &prefix.join("etc"), &prefix.join("var")] {
            fs::create_dir_all(path).unwrap();
        }
        let sandbox = if trusted {
            HookSandbox::for_official_core(&prefix, &keg, &scratch).unwrap()
        } else {
            HookSandbox::new(&prefix, &keg, &scratch).unwrap()
        };
        let output = sandbox
            .command(Path::new("/bin/sh"))
            .unwrap()
            .args([
                "-c",
                r#"
set -eu
if /bin/mkdir -p "$1/var/run"; then test "$2" = yes; else test "$2" = no; fi
if printf bad > "$1/var/foreign"; then exit 21; fi
if printf bad > "$1/var/run/foreign"; then exit 22; fi
if /bin/mkdir "$1/var/run/child"; then exit 23; fi
if /bin/rmdir "$1/var/run"; then exit 24; fi
"#,
                "probe",
            ])
            .arg(&prefix)
            .arg(if allowed { "yes" } else { "no" })
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert_eq!(prefix.join("var/run").is_dir(), allowed);
        if allowed {
            assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_ok());
            fs::remove_dir(prefix.join("var/run")).unwrap();
            symlink(&scratch, prefix.join("var/run")).unwrap();
            assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_err());
            fs::remove_file(prefix.join("var/run")).unwrap();
            fs::remove_dir(prefix.join("var")).unwrap();
            symlink(&scratch, prefix.join("var")).unwrap();
            assert!(HookSandbox::for_official_core(&prefix, &keg, &scratch).is_err());
        }
    }
}
