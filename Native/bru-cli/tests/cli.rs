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
        assert!(help.lines().any(|line| line.trim_start().starts_with("--brew ") && line.contains("compatibility")));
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
            .contains("bru: Homebrew, rebuilt for agents")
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
            assert!(help.lines().any(|line| line.trim_start().starts_with("outdated ") && line.contains("List outdated Homebrew packages and Isotopes")));
            assert_eq!(help.contains("plan FORMULA"), cfg!(debug_assertions));
            assert!(help.contains("secret NAME"));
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
        "e", "ex", "exec", "s", "status",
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

#[test]
fn doctor_reads_repository_signing_override_even_when_the_login_shell_fails() {
    let temp = tempfile::tempdir().unwrap();
    let git = |args: &[&str]| {
        let status = Command::new("/usr/bin/git").current_dir(temp.path())
            .args(args).status().unwrap();
        assert!(status.success());
    };
    git(&["init", "--quiet"]);
    let global = temp.path().join("gitconfig");
    std::fs::write(&global, "[gpg]\nprogram = bru\n[user]\nsigningKey = GLOBAL\n").unwrap();
    let doctor = || {
        let output = Command::new(env!("CARGO_BIN_EXE_bru")).arg("doctor")
            .current_dir(temp.path()).env("GIT_CONFIG_GLOBAL", &global)
            .env("GIT_CONFIG_NOSYSTEM", "1").env("SHELL", "/missing/shell")
            .output().unwrap();
        assert_eq!(output.status.code(), Some(1));
        String::from_utf8(output.stdout).unwrap()
    };
    let report = doctor();
    assert!(report.contains("GLOBAL (global, file:"));
    assert!(report.contains("git config --global --unset user.signingKey"));
    git(&["config", "--local", "user.signingKey", "LOCAL"]);
    let report = doctor();
    assert!(report.contains("LOCAL (local, file:.git/config)"));
    assert!(!report.contains("--global --unset"));
    git(&["config", "--local", "gpg.format", "ssh"]);
    assert!(!doctor().contains("overrides automatic launcher key selection"));
}

#[test]
fn services_cli_help_and_argument_errors_are_local() {
    for mode in [vec![], vec!["--brew"]] {
        let output = Command::new(env!("CARGO_BIN_EXE_bru")).args(&mode).args(["services", "--help"]).output().unwrap();
        assert!(output.status.success());
        assert!(String::from_utf8_lossy(&output.stdout).contains("info FORMULA"));
        for args in [vec!["start"], vec!["run", "--all"], vec!["start", "memcached", "--json"], vec!["info", "../memcached"]] {
            let output = Command::new(env!("CARGO_BIN_EXE_bru")).args(&mode).arg("services").args(args).output().unwrap();
            assert!(!output.status.success());
            assert!(!String::from_utf8_lossy(&output.stderr).contains("unavailable"));
        }
    }
}

#[test]
fn closed_stdout_is_quiet() {
    for args in [
        &["doctor"][..],
        &["--help"],
        &["--version"],
        &["services", "--help"],
        &["list"],
    ] {
        let (reader, writer) = std::io::pipe().unwrap();
        drop(reader);
        let result = Command::new(env!("CARGO_BIN_EXE_bru"))
            .args(args)
            .stdout(writer)
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(0), "{args:?}: {result:?}");
        assert!(result.stderr.is_empty(), "{args:?}: {result:?}");
    }
}

#[test]
fn other_stdout_errors_are_reported() {
    // An unconnected datagram socket fails writes without producing EPIPE.
    let socket = std::os::unix::net::UnixDatagram::unbound().unwrap();
    let result = Command::new(env!("CARGO_BIN_EXE_bru"))
        .arg("doctor")
        .stdout(std::os::fd::OwnedFd::from(socket))
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(1), "{result:?}");
    let error = String::from_utf8(result.stderr).unwrap();
    assert!(error.starts_with("bru: ") && error.contains("os error"), "{error}");
    assert!(!error.contains("panicked"), "{error}");
}
