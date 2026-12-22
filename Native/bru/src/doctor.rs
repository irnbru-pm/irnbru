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
    path: String,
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

async fn probe(app: &Path) -> Result<(Probe, Option<String>)> {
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
    match gui_probe(app).await {
        Ok(probe) => Ok((probe, None)),
        Err(error) => {
            // A user connected over SSH may have no GUI session. The bundle can
            // still inspect ServiceManagement and the installed files directly.
            let report =
                output(Command::new(app.join("Contents/MacOS/IrnBru")).arg("--doctor-probe"))
                    .await?;
            if !report.status.success() {
                return Err("app setup probe failed".into());
            }
            Ok((
                serde_json::from_slice(&report.stdout)?,
                Some(error.to_string()),
            ))
        }
    }
}

async fn gui_probe(app: &Path) -> Result<Probe> {
    let report = tempfile::NamedTempFile::new()?;
    let launched = output(
        Command::new("/usr/bin/open")
            // open forwards its environment. Let Launch Services supply the GUI defaults.
            .env_clear()
            .args(["-n", "-g", "-W", "--stdout"])
            .arg(report.path())
            .arg("-a")
            .arg(app)
            .args(["--args", "--doctor-probe"]),
    )
    .await?;
    if !launched.status.success() {
        return Err(String::from_utf8_lossy(&launched.stderr)
            .trim()
            .to_owned()
            .into());
    }
    Ok(serde_json::from_reader(report.as_file())?)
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

fn resolve(path: &str, name: &str) -> Option<PathBuf> {
    env::split_paths(path)
        .map(|d| d.join(name))
        .find(|p| executable(p))
}

#[derive(Clone, Copy)]
enum Issue {
    Warn,
    Fail,
}

impl Issue {
    // Return whether this result permits a successful doctor exit.
    fn check(
        self,
        out: &mut impl Write,
        label: impl std::fmt::Display,
        healthy: bool,
    ) -> io::Result<bool> {
        let status = match (healthy, self) {
            (true, _) => console::style("ok  ").green(),
            (false, Self::Warn) => console::style("warn").yellow().bold(),
            (false, Self::Fail) => console::style("fail").red().bold(),
        };
        writeln!(out, "  {status}  {label}")?;
        Ok(healthy || matches!(self, Self::Warn))
    }
}

fn paths(
    out: &mut impl Write,
    issue: Issue,
    path: &str,
    names: &[String],
    resolved: &[String],
) -> io::Result<bool> {
    let label = match issue {
        Issue::Warn => "Freshly launched IrnBru app",
        Issue::Fail => "Fresh login shell",
    };
    writeln!(out, "\n{label}")?;
    let mut ok = issue.check(out, format_args!("PATH = {path}"), ordered(path))?;
    for (name, found) in names.iter().zip(resolved) {
        ok &= issue.check(
            out,
            format_args!("{name} → {found}"),
            Path::new(found) == Path::new(BIN).join(name),
        )?;
    }
    Ok(ok)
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
    crate::progress::configure();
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
        Ok((p, gui_error)) => {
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
                ok &= Issue::Fail.check(out, label, healthy)?;
            }
            if !ok {
                writeln!(
                    out,
                    "  Open IrnBru to enable or repair the privileged helper."
                )?;
            }
            if let Some(error) = gui_error {
                Issue::Warn.check(
                    out,
                    format_args!("Could not verify paths for a newly launched app: {error}"),
                    false,
                )?;
            } else {
                let resolved = names
                    .iter()
                    .map(|name| {
                        resolve(&p.path, name)
                            .map_or_else(|| "missing".into(), |v| v.display().to_string())
                    })
                    .collect::<Vec<_>>();
                ok &= paths(out, Issue::Warn, &p.path, &names, &resolved)?;
            }
        }
        Err(e) => {
            ok = Issue::Fail.check(
                out,
                format_args!("Could not verify helper setup or GUI paths: {e}"),
                false,
            )?;
        }
    }
    writeln!(
        out,
        "  Other apps can set their own PATH or use absolute paths."
    )?;
    match login(&names).await {
        Ok((path, resolved)) => {
            if !paths(out, Issue::Fail, &path, &names, &resolved)? {
                ok = false;
                writeln!(
                    out,
                    "  Put /opt/bru/bin before Homebrew in your shell startup and open a new Terminal session."
                )?;
            }
        }
        Err(e) => {
            ok &= Issue::Fail.check(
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
            ok &=
                Issue::Fail.check(out, format_args!("Could not read Git settings: {e}"), false)?;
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
    fn missing_gui_commands_warn_but_missing_shell_commands_fail() {
        for (issue, status, success) in [(Issue::Warn, "warn", true), (Issue::Fail, "fail", false)]
        {
            let mut out = Vec::new();
            assert_eq!(
                paths(
                    &mut out,
                    issue,
                    "/usr/bin:/bin",
                    &["bru".into()],
                    &["missing".into()]
                )
                .unwrap(),
                success
            );
            let report = String::from_utf8(out).unwrap();
            let plain = console::strip_ansi_codes(&report);
            assert!(plain.contains(&format!("  {status}  PATH = /usr/bin:/bin")));
            assert!(plain.contains(&format!("  {status}  bru → missing")));
        }
    }

    #[test]
    fn healthy_shell_passes_after_gui_warnings() {
        let mut out = Vec::new();
        let names = ["bru".into()];
        let mut ok = paths(
            &mut out,
            Issue::Warn,
            "/usr/bin",
            &names,
            &["missing".into()],
        )
        .unwrap();
        ok &= paths(
            &mut out,
            Issue::Fail,
            BIN,
            &names,
            &["/opt/bru/bin/bru".into()],
        )
        .unwrap();
        assert!(ok);
        let report = String::from_utf8(out).unwrap();
        assert!(console::strip_ansi_codes(&report).contains("  ok    bru → /opt/bru/bin/bru"));
    }
}
