#![cfg(target_os = "macos")]

use serde_json::json;
use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::process::Command;

#[test]
fn gdk_pixbuf_generates_cache_in_staged_keg_before_activation() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().canonicalize().unwrap();
    let keg = prefix.join("pkg/gdk-pixbuf/2.44.8");
    let scratch = prefix.join("tmp/job");
    let abi = "lib/gdk-pixbuf-2.0/2.10.0";
    for path in [
        keg.join("bin"),
        keg.join(abi).join("loaders"),
        scratch.clone(),
        prefix.join("etc"),
        prefix.join("opt"),
    ] {
        fs::create_dir_all(path).unwrap();
    }
    let tool = keg.join("bin/gdk-pixbuf-query-loaders");
    fs::write(
        &tool,
        r#"#!/bin/sh
set -eu
test "$#" = 0
test -f "$GDK_PIXBUF_MODULEDIR/fixture.so"
printf 'loader: %s/fixture.so\n' "$GDK_PIXBUF_MODULEDIR"
"#,
    )
    .unwrap();
    fs::set_permissions(&tool, fs::Permissions::from_mode(0o755)).unwrap();
    fs::write(keg.join(abi).join("loaders/fixture.so"), "fixture").unwrap();
    let metadata = json!({"name":"gdk-pixbuf", "tap":"homebrew/core", "dependencies":[],
        "versions":{"stable":"2.44.8"}, "bottle":{"stable":{"files":{}}},
        "post_install_steps":[{"type":"gdk_pixbuf_query_loaders"}]});
    let package = bru::catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    let request = scratch.join("request.json");
    fs::write(
        &request,
        serde_json::to_vec(&json!({"prefix":prefix, "name":"gdk-pixbuf",
        "version":"2.44.8", "stable":"2.44.8", "scratch":scratch,
        "steps":bru::hooks::package_steps(&package, &keg).unwrap()}))
        .unwrap(),
    )
    .unwrap();
    for upgrade in [false, true] {
        if upgrade {
            let old = prefix.join("pkg/gdk-pixbuf/old/bin");
            fs::create_dir_all(&old).unwrap();
            let old_tool = old.join("gdk-pixbuf-query-loaders");
            fs::write(&old_tool, "#!/bin/sh\nexit 99\n").unwrap();
            fs::set_permissions(&old_tool, fs::Permissions::from_mode(0o755)).unwrap();
            symlink(old.parent().unwrap(), prefix.join("opt/gdk-pixbuf")).unwrap();
        }
        let output = Command::new(env!("CARGO_BIN_EXE_bru-worker"))
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .arg(&request)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert_eq!(
            fs::read_to_string(keg.join(abi).join("loaders.cache")).unwrap(),
            format!(
                "loader: {}/fixture.so\n",
                keg.join(abi).join("loaders").display()
            )
        );
        assert!(!prefix.join("lib/gdk-pixbuf-2.0").exists());
        if !upgrade {
            assert!(!prefix.join("opt/gdk-pixbuf").exists());
        }
    }
}
