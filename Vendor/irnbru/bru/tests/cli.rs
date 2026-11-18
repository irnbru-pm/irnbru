use std::process::Command;

#[test]
fn compatibility_is_selected_by_symlink_or_explicit_mode() {
    let temp = tempfile::tempdir().unwrap();
    let brew = temp.path().join("brew");
    std::os::unix::fs::symlink(env!("CARGO_BIN_EXE_bru"), &brew).unwrap();
    for (program, prefix) in [
        (brew.as_path(), vec![]),
        (
            std::path::Path::new(env!("CARGO_BIN_EXE_bru")),
            vec!["--brew"],
        ),
    ] {
        let output = Command::new(program)
            .args(&prefix)
            .arg("--help")
            .output()
            .unwrap();
        assert!(output.status.success());
        let help = String::from_utf8(output.stdout).unwrap();
        assert!(help.contains("brew compatibility"));
        assert!(help.contains("https://formulae.brew.sh"));
        let output = Command::new(program)
            .args(&prefix)
            .args(["install", "--cask", "firefox"])
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert!(
            String::from_utf8(output.stderr)
                .unwrap()
                .contains("unsupported option")
        );
        let output = Command::new(program)
            .args(&prefix)
            .arg("--prefix")
            .output()
            .unwrap();
        assert!(output.status.success());
        assert_eq!(output.stdout, b"/opt/bru\n");
    }
    let output = Command::new(env!("CARGO_BIN_EXE_bru"))
        .arg("--help")
        .output()
        .unwrap();
    assert!(
        String::from_utf8(output.stdout)
            .unwrap()
            .contains("https://formulae.brew.sh")
    );
}

#[test]
fn help_uses_canonical_commands_and_plain_output() {
    for mode in [vec![], vec!["--brew"]] {
        for (key, value) in [
            ("NO_COLOR", "1"),
            ("TERM", "dumb"),
            ("TERM", "xterm-256color"),
        ] {
            let output = Command::new(env!("CARGO_BIN_EXE_bru"))
                .args(&mode)
                .arg("--help")
                .env(key, value)
                .output()
                .unwrap();
            assert!(output.status.success());
            let help = String::from_utf8(output.stdout).unwrap();
            assert!(!help.contains('\x1b'));
            assert!(help.contains("install FORMULA..."));
            assert!(help.contains("outdated             List outdated Homebrew packages"));
            assert_eq!(help.contains("plan FORMULA"), cfg!(debug_assertions));
            assert!(help.contains("od also means outdated."));
            assert!(help.contains("Package commands accept unique prefixes"));
            assert!(help.contains("ls also means list. rm means uninstall."));
            assert!(help.contains("bless [-e] PATH"));
            assert!(help.contains("run PATH [ARGS...]"));
            assert!(help.contains("unbless PATH"));
            assert!(!help.contains("alias:"));
            assert!(!help.contains("install --reinstall"));
            assert!(!help.contains("info FORMULA"));
            assert!(!help.contains("alias: rm"));
            assert!(!help.contains("up=update"));
            assert!(!help.contains("update | cleanup"));
        }
    }
}

#[test]
fn ambiguous_commands_fail_before_installation_checks() {
    for args in [vec!["u"], vec!["--brew", "u"]] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru"))
            .args(args)
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert!(
            String::from_utf8(output.stderr)
                .unwrap()
                .contains("ambiguous command \"u\": uninstall, upgrade")
        );
    }
    for command in [
        "e", "ex", "exec", "s", "services", "status",
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru"))
            .args([command, "--help"])
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert!(
            String::from_utf8(output.stderr)
                .unwrap()
                .contains("unknown command")
        );
    }
}

#[test]
fn obsolete_executable_aliases_fail_without_dispatch() {
    let temp = tempfile::tempdir().unwrap();
    for name in ["brx", "brux"] {
        let link = temp.path().join(name);
        std::os::unix::fs::symlink(env!("CARGO_BIN_EXE_bru"), &link).unwrap();
        let output = Command::new(link).arg("ls").output().unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert!(
            String::from_utf8(output.stderr)
                .unwrap()
                .contains("execution aliases are unsupported")
        );
    }
}

#[test]
fn script_runner_is_linked_into_bru_and_validates_before_ipc() {
    for (arguments, message) in [
        (vec!["bless"], "Missing script path."),
        (vec!["run", "/nonexistent-irnbru-script-fixture"], "script could not be opened securely"),
        (vec!["unbless", "/unused", "extra"], "Unexpected arguments."),
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru")).args(arguments).output().unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert!(String::from_utf8(output.stderr).unwrap().contains(message));
    }
}
