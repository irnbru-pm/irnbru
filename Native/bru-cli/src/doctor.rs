use crate::Result;
use serde::Deserialize;
use std::{
    env, fs,
    io::{self, Write},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::process::Command;

const BIN: &str = "/opt/bru/bin";
const APP: &str = "/Applications/IrnBru.app";

#[derive(Deserialize)]
struct Probe {
    registered: bool,
    enabled: bool,
    responding: bool,
    files: FileChecks,
}

#[derive(Deserialize)]
struct FileChecks {
    prefix: bool,
    paths: bool,
    cli: bool,
}

async fn output(command: &mut Command) -> Result<std::process::Output> {
    let child = command.kill_on_drop(true).stdin(Stdio::null()).output();
    Ok(tokio::time::timeout(Duration::from_secs(15), child)
        .await
        .map_err(|_| "check timed out")??)
}

async fn probe(app: &Path) -> Result<Probe> {
    let plist = app.join("Contents/Info.plist");
    let capability = output(
        Command::new("/usr/bin/plutil")
            .args(["-extract", "IrnBruDoctor", "raw", "-o", "-"])
            .arg(plist),
    )
    .await?;
    if !capability.status.success() || capability.stdout.trim_ascii() != b"true" {
        return Err(
            "install the matching IrnBru app to check its helper and GUI environment".into(),
        );
    }
    let report =
        output(Command::new(app.join("Contents/MacOS/IrnBru")).arg("--doctor-probe")).await?;
    if !report.status.success() {
        return Err("app setup probe failed".into());
    }
    Ok(serde_json::from_slice(&report.stdout)?)
}

fn executable(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        && std::ffi::CString::new(path.as_os_str().as_encoded_bytes())
            .is_ok_and(|p| unsafe { libc::access(p.as_ptr(), libc::X_OK) == 0 })
}

fn sample() -> Vec<String> {
    let mut names = vec!["bru".to_string()];
    let mut installed: Vec<_> = fs::read_dir(BIN)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| executable(&e.path()))
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|s| {
            s.starts_with(|c: char| c.is_ascii_alphanumeric())
                && s.bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b".-_+".contains(&c))
        })
        .collect();
    installed.sort_by_key(|s| {
        (
            usize::from(!["git", "gh", "node", "jq", "aws"].contains(&s.as_str())),
            s.clone(),
        )
    });
    names.extend(installed.into_iter().filter(|s| s != "bru").take(5));
    names
}

fn ordered(path: &str) -> bool {
    let custom_brew = env::var_os("HOMEBREW_PREFIX").map(|p| PathBuf::from(p).join("bin"));
    for dir in env::split_paths(path) {
        if dir == Path::new(BIN) {
            return true;
        }
        if dir == Path::new("/opt/homebrew/bin")
            || (dir == Path::new("/usr/local/bin") && dir.join("brew").is_file())
            || Some(&dir) == custom_brew.as_ref()
        {
            return false;
        }
    }
    false
}

fn check(out: &mut impl Write, label: impl std::fmt::Display, healthy: bool) -> io::Result<bool> {
    let status = if healthy {
        console::style("ok  ").green()
    } else {
        console::style("fail").red().bold()
    };
    writeln!(out, "  {status}  {label}")?;
    Ok(healthy)
}

fn paths(
    out: &mut impl Write,
    current: &str,
    path: &str,
    names: &[String],
    resolved: &[String],
) -> io::Result<bool> {
    writeln!(out, "\nCurrent shell")?;
    let current_ok = check(out, format_args!("PATH = {current}"), ordered(current))?;
    writeln!(out, "\nFresh login shell")?;
    let login_ok = check(out, format_args!("PATH = {path}"), ordered(path))?;
    let mut commands_ok = true;
    for (name, found) in names.iter().zip(resolved) {
        commands_ok &= check(
            out,
            format_args!("{name} → {found}"),
            Path::new(found) == Path::new(BIN).join(name),
        )?;
    }
    if !login_ok {
        writeln!(
            out,
            "  Put /opt/bru/bin before Homebrew in your shell startup and open a new Terminal session."
        )?;
    } else if !current_ok {
        writeln!(
            out,
            "  Your current PATH is stale. Open a new login shell or Terminal window."
        )?;
    } else if commands_ok {
        writeln!(
            out,
            "  If you still get Homebrew binaries, run `hash -r` in bash or zsh to clear cached command paths."
        )?;
    }
    if login_ok && !commands_ok {
        writeln!(
            out,
            "  Check your shell startup for aliases or other commands that override /opt/bru/bin."
        )?;
    }
    Ok(current_ok && login_ok && commands_ok)
}

async fn login(names: &[String]) -> Result<(String, Vec<String>)> {
    let shell = env::var("SHELL")?;
    let basename = Path::new(&shell).file_name().and_then(|s| s.to_str());
    let script = match basename {
        Some("bash" | "sh" | "zsh" | "ksh") => {
            r#"printf '\0bru-doctor\0%s\0' "$PATH"; for n do command -v "$n" || printf 'missing\n'; done"#
        }
        Some("fish") => {
            r#"printf '\0bru-doctor\0%s\0' (string join : $PATH); for n in $argv; type -p $n; or echo missing; end"#
        }
        _ => return Err(format!("unsupported login shell {shell}").into()),
    };
    let mut command = Command::new(&shell);
    command
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .args(["-lic", script]);
    if basename != Some("fish") {
        command.arg("bru-doctor");
    }
    let result = output(command.args(names)).await?;
    let snapshot = std::str::from_utf8(&result.stdout)?
        .rsplit_once("\0bru-doctor\0")
        .and_then(|(_, s)| s.split_once('\0'))
        .ok_or("shell did not report its PATH")?;
    let resolved: Vec<_> = snapshot
        .1
        .lines()
        .take(names.len())
        .map(String::from)
        .collect();
    if !result.status.success() || resolved.len() != names.len() {
        return Err("shell lookup incomplete".into());
    }
    Ok((snapshot.0.into(), resolved))
}

async fn git_signing() -> Result<Option<String>> {
    let config = output(Command::new("git").args([
        "config",
        "--null",
        "--show-scope",
        "--show-origin",
        "--get-regexp",
        r"^gpg\.(program|openpgp\.program|format)$|^user\.signingkey$",
    ]))
    .await?;
    if config.status.code() == Some(1) && config.stdout.is_empty() {
        return Ok(None);
    }
    if !config.status.success() {
        return Err(String::from_utf8_lossy(&config.stderr)
            .trim()
            .to_owned()
            .into());
    }
    Ok(Some(String::from_utf8(config.stdout)?))
}

fn print_signing_settings(out: &mut impl Write, config: &str) -> io::Result<()> {
    let mut format = "openpgp";
    let mut program = "";
    let mut signing_key = None;
    let fields: Vec<_> = config.split_terminator('\0').collect();
    for record in fields.chunks_exact(3) {
        let (key, value) = record[2].split_once('\n').unwrap_or((record[2], ""));
        match key {
            "gpg.program" | "gpg.openpgp.program" => program = value,
            "gpg.format" => format = value,
            "user.signingkey" => signing_key = Some((record[0], record[1], value)),
            _ => {}
        }
    }
    if format.eq_ignore_ascii_case("openpgp")
        && matches!(
            program,
            "bru"
                | "/opt/bru/bin/bru"
                | "/Applications/IrnBru.app/Contents/MacOS/bru"
                | "/Applications/IrnBru.app/Contents/MacOS/bru-gpg"
        )
    {
        if let Some((scope, origin, value)) = signing_key.filter(|(_, _, v)| !v.is_empty()) {
            writeln!(
                out,
                "  user.signingKey = {value} ({scope}, {origin}) overrides automatic launcher key selection."
            )?;
            if scope == "global" {
                writeln!(
                    out,
                    "  To restore automatic selection, run git config --global --unset user.signingKey."
                )?;
            }
            writeln!(
                out,
                "  To select a key for this repository, set its full fingerprint with git config --local user.signingKey. commit.gpgsign can stay enabled."
            )?;
        } else {
            writeln!(out, "  IrnBru uses automatic launcher key selection.")?;
        }
    } else {
        writeln!(out, "  Git uses another signing configuration.")?;
    }
    Ok(())
}

pub fn run() -> Result<()> {
    use std::io::IsTerminal;
    console::set_colors_enabled(
        io::stdout().is_terminal()
            && !console::is_dumb()
            && env::var_os("NO_COLOR").is_none()
            && console::colors_enabled(),
    );
    let report = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(diagnose(&mut io::stdout()));
    match report {
        Ok(true) => Ok(()),
        Ok(false) => Err("some checks failed".into()),
        Err(e) if e.kind() == io::ErrorKind::BrokenPipe => Ok(()),
        Err(e) => Err(e.into()),
    }
}

async fn diagnose(out: &mut impl Write) -> io::Result<bool> {
    let names = sample();
    let mut ok = true;
    writeln!(out, "Helper setup")?;
    // Also allow a developer to run the CLI inside a freshly built signed bundle.
    let executable = env::current_exe()?;
    let app = executable
        .ancestors()
        .nth(3)
        .filter(|p| {
            p.extension().is_some_and(|e| e == "app") && p.join("Contents/MacOS/bru") == executable
        })
        .unwrap_or(Path::new(APP));
    match probe(app).await {
        Ok(p) => {
            for (label, healthy) in [
                ("Helper registered", p.registered),
                ("Helper enabled", p.enabled),
                ("Helper responding", p.responding),
                ("Protected /opt/bru directory", p.files.prefix),
                (
                    "Protected /etc/paths.d/bru contains /opt/bru/bin",
                    p.files.paths,
                ),
                ("Installed bru matches the signed bundled CLI", p.files.cli),
            ] {
                ok &= check(out, label, healthy)?;
            }
            if !ok {
                writeln!(
                    out,
                    "  Open IrnBru to enable or repair the privileged helper."
                )?;
            }
        }
        Err(e) => {
            ok = check(
                out,
                format_args!("Could not verify helper setup: {e}"),
                false,
            )?;
        }
    }
    match login(&names).await {
        Ok((path, resolved)) => {
            let current = env::var_os("PATH").unwrap_or_default();
            ok &= paths(out, &current.to_string_lossy(), &path, &names, &resolved)?;
        }
        Err(e) => {
            ok &= check(
                out,
                format_args!("Fresh login shell could not be verified: {e}"),
                false,
            )?;
        }
    }
    writeln!(out, "\nGit signing (current directory)")?;
    match git_signing().await {
        Ok(Some(config)) => print_signing_settings(out, &config)?,
        Ok(None) => writeln!(out, "  Git uses its default signing configuration.")?,
        Err(e) => {
            ok &= check(out, format_args!("Could not read Git settings: {e}"), false)?;
        }
    }
    writeln!(
        out,
        "After verifying your migrated commands, review remaining Homebrew packages, casks and custom taps before optionally uninstalling Homebrew."
    )?;
    Ok(ok)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_advice_depends_on_bru_precedence() {
        let brew_first = "/opt/homebrew/bin:/opt/bru/bin";
        for (current, login, healthy, advice) in [
            (brew_first, BIN, false, "PATH is stale"),
            ("/usr/bin:/bin", BIN, false, "PATH is stale"),
            (brew_first, brew_first, false, "shell startup"),
            (BIN, brew_first, false, "shell startup"),
            (
                "/usr/bin:/opt/bru/bin:/opt/homebrew/bin",
                BIN,
                true,
                "hash -r",
            ),
        ] {
            let mut out = Vec::new();
            let result = paths(
                &mut out,
                current,
                login,
                &["bru".into()],
                &["/opt/bru/bin/bru".into()],
            )
            .unwrap();
            let report = String::from_utf8(out).unwrap();
            assert_eq!(result, healthy, "{report}");
            for hint in ["PATH is stale", "shell startup", "hash -r"] {
                assert_eq!(report.contains(hint), hint == advice, "{report}");
            }
        }
    }

    #[test]
    fn login_shell_must_resolve_installed_commands_from_bru() {
        let names = ["bru".into()];
        for (path, found, expected) in [
            (BIN, "/opt/bru/bin/bru", true),
            ("/usr/bin:/bin", "missing", false),
            (BIN, "/usr/local/bin/bru", false),
            ("/opt/homebrew/bin:/opt/bru/bin", "/opt/bru/bin/bru", false),
        ] {
            let mut out = Vec::new();
            assert_eq!(
                paths(&mut out, BIN, path, &names, &[found.into()]).unwrap(),
                expected
            );
            let report = String::from_utf8(out).unwrap();
            let plain = console::strip_ansi_codes(&report);
            assert!(plain.contains("Fresh login shell"));
            assert_eq!(plain.contains("hash -r"), expected);
            assert_eq!(plain.contains("  fail  "), !expected);
        }
    }
}
