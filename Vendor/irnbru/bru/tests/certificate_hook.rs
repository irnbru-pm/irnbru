//! Exercise the real, hash-recognized Homebrew CA hook without a download.
use serde_json::json;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;

#[test]
fn certificate_hook_creates_public_bundle_without_shared_writes_or_chmod() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().canonicalize().unwrap();
    let keg = prefix.join("pkg/ca-certificates/2026-10-20");
    let scratch = prefix.join("tmp/job");
    for path in [
        keg.join("libexec"),
        keg.join("share/ca-certificates"),
        scratch.clone(),
        prefix.join("etc"),
    ] {
        std::fs::create_dir_all(path).unwrap();
    }
    let fixtures =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../zb_io/fixtures/ca-bundle");
    let script = keg.join("libexec/post-install");
    std::fs::copy(fixtures.join("post-install-da9391b4.sh"), &script).unwrap();
    std::fs::set_permissions(script, std::fs::Permissions::from_mode(0o755)).unwrap();
    std::fs::copy(
        fixtures.join("root-ca.pem"),
        keg.join("share/ca-certificates/cacert.pem"),
    )
    .unwrap();
    std::fs::write(prefix.join("etc/sentinel"), "unchanged").unwrap();
    let metadata = json!({"name":"ca-certificates", "tap":"homebrew/core", "dependencies":[],
        "versions":{"stable":"2026-10-20"}, "bottle":{"stable":{"files":{}}},
        "post_install_steps":[{"type":"run", "command":{"base":"libexec","path":"post-install"},
            "args":["{{pkgshare}}/cacert.pem", "{{pkgetc}}/cert.pem"]}]});
    let package = bru::catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    let request = scratch.join("request.json");
    std::fs::write(
        &request,
        serde_json::to_vec(&json!({"prefix":prefix, "name":"ca-certificates",
        "version":"2026-10-20", "stable":"2026-10-20", "scratch":scratch,
        "steps":bru::hooks::package_steps(&package, &keg).unwrap()}))
        .unwrap(),
    )
    .unwrap();
    let mut command = std::process::Command::new(env!("CARGO_BIN_EXE_bru-worker"));
    command
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("HOME", &scratch)
        .env("TMPDIR", &scratch)
        .arg(&request);
    unsafe {
        command.pre_exec(|| {
            libc::umask(0o022);
            Ok(())
        });
    }
    let adapted = std::fs::read(&request).unwrap();
    let mut original: serde_json::Value = serde_json::from_slice(&adapted).unwrap();
    original["steps"] = package.metadata["post_install_steps"].clone();
    std::fs::write(&request, serde_json::to_vec(&original).unwrap()).unwrap();
    let denied = command.output().unwrap();
    assert!(!denied.status.success());
    assert!(
        String::from_utf8_lossy(&denied.stderr)
            .contains("creating directory: Operation not permitted")
    );
    std::fs::write(&request, adapted).unwrap();
    let output = command.output().unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let bundle = keg.join("etc/ca-certificates/cert.pem");
    assert!(
        std::fs::read_to_string(&bundle)
            .unwrap()
            .contains("-----BEGIN CERTIFICATE-----")
    );
    assert_eq!(
        std::fs::metadata(bundle).unwrap().permissions().mode() & 0o777,
        0o644
    );
    assert!(!prefix.join("etc/ca-certificates").exists());
    assert_eq!(
        std::fs::read_to_string(prefix.join("etc/sentinel")).unwrap(),
        "unchanged"
    );
}
