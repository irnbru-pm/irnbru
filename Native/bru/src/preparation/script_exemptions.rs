//! Every entry is reviewed code, invocation and subprocess authority, not a package-wide bypass.
use super::{Result, hash};
use std::io::{Read, Seek, SeekFrom};
use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};
use zb_core::PostInstallStep;

pub(crate) struct Exemption {
    package: &'static str,
    recipe: &'static str,
    script: &'static str,
    arguments: &'static [&'static str],
    executables: &'static [&'static str],
}
const EXEMPTIONS: &[Exemption] = &[Exemption {
    package: "ca-certificates",
    recipe: include_str!("../../preparation/ca-certificates.json"),
    script: "libexec/post-install",
    arguments: &[
        "share/ca-certificates/cacert.pem",
        "etc/ca-certificates/cert.pem",
    ],
    executables: &[
        "/bin/bash",
        "/bin/mkdir",
        "/usr/bin/mktemp",
        "/bin/rm",
        "/usr/bin/awk",
        "/usr/bin/grep",
        "/bin/cat",
        "/usr/bin/uname",
        "/usr/bin/openssl",
        "/usr/bin/security",
        "/bin/chmod",
        "/bin/mv",
    ],
}];

pub(crate) fn executable_rules() -> String {
    let mut paths = std::collections::BTreeSet::new();
    for exemption in EXEMPTIONS {
        paths.extend(exemption.executables.iter().copied());
    }
    paths
        .into_iter()
        .map(|p| format!("(literal \"{p}\")"))
        .collect::<Vec<_>>()
        .join(" ")
}

pub(super) fn find(name: &str, step: &PostInstallStep) -> Result<&'static Exemption> {
    for exemption in EXEMPTIONS.iter().filter(|e| e.package == name) {
        let recipe: Vec<PostInstallStep> = serde_json::from_str(exemption.recipe)?;
        if recipe.as_slice() == std::slice::from_ref(step) {
            return Ok(exemption);
        }
    }
    Err(format!("{name}: unsupported run step; an exact script and invocation exemption must be reviewed before installation").into())
}

// Only Snapshot::find marks a package reviewed. Never take script authority
// from live Homebrew records, tap metadata, or a matching filename alone.
pub(crate) fn approved_digest(package: &crate::catalog::Package) -> Result<Option<&str>> {
    let Some(exemption) = EXEMPTIONS.iter().find(|e| e.package == package.formula.name) else {
        return Ok(None);
    };
    let metadata = &package.metadata;
    let recipe: serde_json::Value = serde_json::from_str(exemption.recipe)?;
    if !package.has_reviewed_core_pin()
        || package.source != crate::catalog::PackageSource::Homebrew
        || metadata["post_install_steps"] != recipe
    {
        return Err("Expected a signed core pin with the supported CA invocation".into());
    }
    let scripts = metadata["irnbru_reviewed_scripts"].as_object();
    let digest = scripts.filter(|s| s.len() == 1)
        .and_then(|s| s.get(exemption.script)?.as_str())
        .filter(|d| d.len() == 64 && d.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()))
        .ok_or("Missing or invalid reviewed CA script SHA-256")?;
    Ok(Some(digest))
}

impl Exemption {
    pub(super) fn verify(&self, root: &Path, expected: &str) -> Result<String> {
        let script = root.join(self.script);
        let info = fs::symlink_metadata(&script)?;
        if script.canonicalize()? != script || !info.is_file() || info.len() > 65536 {
            return Err("Invalid reviewed script path or size".into());
        }
        let contents = fs::read_to_string(&script)?;
        if contents.is_empty() || contents.contains('\0') || hash(contents.as_bytes()) != expected {
            return Err(format!(
                "{}: exempted script changed; review required (expected SHA-256 {})",
                self.package, expected
            ).into());
        }
        for argument in self.arguments {
            let mut path = root.to_path_buf();
            for part in Path::new(argument).components() {
                path.push(part);
                if fs::symlink_metadata(&path).is_ok_and(|m| m.is_symlink()) {
                    return Err("redirected script argument".into());
                }
            }
        }
        Ok(contents)
    }
    pub(super) fn run(&self, root: &Path, expected: &str) -> Result<()> {
        let contents = self.verify(root, expected)?;
        let root_string = root.to_str().ok_or("non-UTF8 preparation path")?;
        if root_string.contains(['"', '\\']) || root_string.chars().any(char::is_control) {
            return Err("invalid sandbox path".into());
        }
        let executables = self
            .executables
            .iter()
            .map(|p| format!("(literal \"{p}\")"))
            .collect::<Vec<_>>()
            .join(" ");
        let profile = format!(
            r#"(version 1)
(deny default)
(allow sysctl-read file-read-metadata)
(allow file-read* file-map-executable (literal "/") (subpath "{root_string}") (subpath "/System") (subpath "/usr") (subpath "/bin") (subpath "/private/var/db/dyld") (subpath "/private/var/select") (subpath "/Library/Apple") (subpath "/private/etc") (literal "/Library/Keychains/System.keychain") (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write* (subpath "{root_string}") (literal "/dev/null"))
(deny file-write-setugid)
(allow process-fork)
(allow process-exec {executables})
(allow mach-lookup (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent") (global-name "com.apple.SecurityServer") (global-name "com.apple.system.opendirectoryd.libinfo"))
"#
        );
        let log_file = tempfile::NamedTempFile::new_in(root)?;
        let mut log = log_file.reopen()?;
        // Seatbelt rejects a different second profile; production children inherit
        // the job sandbox. Standalone development tests still require confinement.
        let mut command = if crate::preparation_sandbox::active() {
            Command::new("/bin/bash")
        } else {
            let mut command = Command::new("/usr/bin/sandbox-exec");
            command.args(["-p", &profile, "/bin/bash"]);
            command
        };
        command
            // Execute the bytes just verified, without reopening the staged path.
            // Bash uses the following path as $0 and keeps the two fixed arguments.
            .args(["--noprofile", "--norc", "-c", &contents])
            .arg(root.join(self.script))
            .args(self.arguments.iter().map(|a| root.join(a)))
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("LC_ALL", "C")
            .env("HOME", root)
            .env("TMPDIR", root)
            .current_dir(root)
            .stdin(Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log.try_clone()?);
        let mut child = command.spawn()?;
        let started = Instant::now();
        let mut exit = None;
        let result = loop {
            if let Some(status) = child.try_wait()? {
                exit = Some(status);
                break status.success();
            }
            if started.elapsed() > Duration::from_secs(120)
                || crate::cancel::requested()
                || log.metadata()?.len() > 1024 * 1024
            {
                break false;
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        // Keep descendants in the daemon-owned worker process group for cancellation.
        if !result {
            let _ = child.kill();
        }
        let _ = child.wait();
        if !result {
            let len = log.metadata()?.len();
            log.seek(SeekFrom::Start(len.saturating_sub(8192)))?;
            let mut tail = String::new();
            log.take(8192).read_to_string(&mut tail)?;
            return Err(format!(
                "{}: exempted script failed ({exit:?}), timed out or was canceled: {}",
                self.package,
                tail.trim()
            )
            .into());
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) fn run_fixture(package: &crate::catalog::Package, root: &Path) -> Result<()> {
    let name = &package.formula.name;
    let steps = super::hooks::validate(name, &package.metadata)?;
    super::hooks::prepare_files(name, &package.formula.effective_version(), root, &steps, approved_digest(package)?)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[cfg(target_os = "macos")]
    fn reviewed_script_can_write_only_its_keg_and_cannot_execute_unlisted_tools() {
        let temp = tempfile::tempdir().unwrap();
        let outer = temp.path().canonicalize().unwrap();
        let root = outer.join("keg");
        fs::create_dir(&root).unwrap();
        fs::write(outer.join("outside"), "untouched").unwrap();
        let contents = "printf allowed > allowed\nif printf bad > ../outside; then exit 1; fi\nif /usr/bin/true; then exit 1; fi\nexit 0\n";
        let exemption = Exemption {
            package: "fixture",
            recipe: "[]",
            script: "script",
            arguments: &[],
            executables: &["/bin/bash"],
        };
        fs::write(root.join("script"), contents).unwrap();
        exemption.run(&root, &hash(contents.as_bytes())).unwrap();
        assert_eq!(
            fs::read_to_string(outer.join("outside")).unwrap(),
            "untouched"
        );
        assert_eq!(fs::read_to_string(root.join("allowed")).unwrap(), "allowed");
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        fs::write(
            root.join("url"),
            format!(
                "http://127.0.0.1:{}/\n",
                listener.local_addr().unwrap().port()
            ),
        )
        .unwrap();
        let contents = "read url < url\nif /usr/bin/curl --silent --max-time 2 \"$url\"; then exit 1; fi\nexit 0\n";
        let network = Exemption {
            package: "fixture",
            recipe: "[]",
            script: "script",
            arguments: &[],
            executables: &["/bin/bash", "/usr/bin/curl"],
        };
        fs::write(root.join("script"), contents).unwrap();
        network.run(&root, &hash(contents.as_bytes())).unwrap();
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    #[tokio::test]
    async fn every_exempt_script_matches_the_reviewed_recipe_and_bottle_script_digest() {
        let catalog = crate::catalog::Catalog::for_update_test(String::new());
        for exemption in EXEMPTIONS {
            let package = catalog.fetch(exemption.package).await.unwrap();
            assert!(package.has_reviewed_core_pin());
            let recipe: serde_json::Value = serde_json::from_str(exemption.recipe).unwrap();
            assert_eq!(package.metadata["post_install_steps"], recipe);
            assert_eq!(
                package.metadata["irnbru_reviewed_scripts"][exemption.script],
                approved_digest(&package).unwrap().unwrap()
            );
        }
    }

    #[test]
    fn exact_bytes_and_invocation_are_required() {
        let steps: Vec<PostInstallStep> = serde_json::from_str(EXEMPTIONS[0].recipe).unwrap();
        assert!(find("another-package", &steps[0]).is_err());
        let mut changed = steps[0].clone();
        if let zb_core::StepAction::Run { args, .. } = &mut changed.action {
            args.push("extra".into());
        }
        assert!(find("ca-certificates", &changed).is_err());
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().canonicalize().unwrap();
        fs::create_dir(root.join("libexec")).unwrap();
        let contents = b"echo reviewed";
        let digest = hash(contents);
        fs::write(root.join(EXEMPTIONS[0].script), contents).unwrap();
        EXEMPTIONS[0].verify(&root, &digest).unwrap();
        fs::write(root.join(EXEMPTIONS[0].script), "#!/bin/bash\ntrue\n").unwrap();
        assert!(EXEMPTIONS[0].verify(&root, &digest).is_err());
    }
}
