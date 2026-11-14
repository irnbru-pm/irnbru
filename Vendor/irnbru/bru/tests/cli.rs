use std::process::Command;

#[test]
fn missing_formula_reports_usage() {
    for (command, canonical, arguments) in [
        ("install", "install", "FORMULA..."),
        ("i", "install", "FORMULA..."),
        ("instal", "install", "FORMULA..."),
        ("uninstall", "uninstall", "FORMULA..."),
        ("un", "uninstall", "FORMULA..."),
        ("plan", "plan", "FORMULA..."),
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru"))
            .arg(command)
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert_eq!(
            String::from_utf8(output.stderr).unwrap(),
            format!("bru: {canonical} requires a formula; usage: bru {canonical} {arguments}\n"),
            "command: {command}"
        );
    }
}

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
            assert!(help.contains("Commands accept unique prefixes"));
            assert!(help.contains("ls also means list."));
            assert!(!help.contains("alias:"));
            assert!(help.contains("install --reinstall FORMULA..."));
            assert!(!help.contains("info FORMULA"));
            assert!(!help.contains("alias: rm"));
            assert!(!help.contains("up=update"));
            assert!(!help.contains("update | cleanup"));
            assert!(help.lines().all(|line| line.chars().count() <= 40));
        }
    }
}

#[test]
fn reinstall_flag_requires_a_formula() {
    for args in [
        vec!["install", "--reinstall"],
        vec!["i", "--reinstall"],
        vec!["--brew", "install", "--reinstall"],
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru"))
            .args(args)
            .output()
            .unwrap();
        assert_eq!(output.status.code(), Some(1));
        assert_eq!(
            String::from_utf8(output.stderr).unwrap(),
            "bru: install requires a formula; usage: bru install --reinstall FORMULA...\n"
        );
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
    for command in ["e", "ex", "exec"] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru"))
            .args([command, "--help"])
            .output()
            .unwrap();
        assert!(output.status.success());
        assert!(
            String::from_utf8(output.stdout)
                .unwrap()
                .starts_with("bru exec ")
        );
    }
}
