#![cfg(target_os = "macos")]

use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Write,
    process::{Command, Stdio},
};

#[test]
fn sandboxed_invocation_binds_digest_and_forwards_formula_arguments() {
    let work = tempfile::tempdir().unwrap();
    let stage = work.path().canonicalize().unwrap();
    let vendor = stage.join("vendor");
    fs::create_dir(&vendor).unwrap();
    for slot in ["bash", "fish", "zsh"] {
        fs::create_dir_all(stage.join("tool-output").join(slot)).unwrap();
    }
    let exe = vendor.join("example");
    let source = stage.join("example.c");
    fs::write(
        &source,
        r#"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc != 3 || !getenv("SHELL") || strcmp(argv[2], getenv("SHELL"))) return 1;
    const char *home = getenv("HOME");
    if (!home) return 2;
    if (!strcmp(argv[2], "zsh")) {
        char path[4096];
        if (!strcmp(home, "/var/empty") || snprintf(path, sizeof(path), "%s/cache", home) >= sizeof(path)) return 3;
        FILE *cache = fopen(path, "wx");
        if (!cache || fclose(cache)) return 4;
    } else if (strcmp(home, "/var/empty")) return 5;
    printf("%s %s\n", argv[1], argv[2]);
    return 0;
}
"#,
    )
    .unwrap();
    assert!(
        Command::new("/usr/bin/cc")
            .arg(source)
            .arg("-o")
            .arg(&exe)
            .status()
            .unwrap()
            .success()
    );
    let digest = Sha256::digest(fs::read(exe).unwrap());
    let run = |shell: &str, digest: &[u8]| {
        let mut child = Command::new(env!("CARGO_BIN_EXE_bru-prepare"))
            .arg("--tap-invocation")
            .arg(&stage)
            .arg(shell)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let gate = serde_json::to_vec(&serde_json::json!({
            "member": "example",
            "invocation":{"digest": digest.iter().map(|b| format!("{b:02x}")).collect::<String>(),
                "args":["generate-script", shell], "shell":shell, "prefix_env":[], "build_home":shell == "zsh"}
        }))
        .unwrap();
        child.stdin.take().unwrap().write_all(&gate).unwrap();
        child.wait_with_output().unwrap()
    };
    for shell in ["bash", "zsh", "fish"] {
        let output = run(shell, &digest);
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert_eq!(
            output.stdout,
            format!("generate-script {shell}\n").as_bytes()
        );
    }
    assert!(stage.join("tool-home-zsh/cache").is_file());
    assert!(!stage.join("tool-output/zsh/cache").exists());
    for rejected in [run("fish", &[0; 32]), run("--version", &digest)] {
        assert!(!rejected.status.success());
        assert!(rejected.stdout.is_empty());
    }
}
