//! Reviewed vendor completion invocations. Each child enters its own sandbox before
//! the networked preparation worker starts. Its private pipe gates vendor exec.
use super::{Result, hex};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    ffi::CString,
    fs::{self, File},
    io::{Read, Seek, Write},
    os::unix::process::CommandExt,
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

const SHELLS: [&str; 3] = ["bash", "zsh", "fish"];

#[derive(serde::Deserialize)]
pub struct Pin {
    revision: String,
    version: String,
    formula_sha256: String,
    pub(super) url: String,
    sha256: String,
    binary: String,
    binary_sha256: String,
    bundle: Option<String>,
    #[serde(default)]
    pub(super) libexec_files: Vec<PrivateFile>,
    argument: String,
    direct_shells: Option<Vec<String>>,
    #[serde(default)]
    bun_install: bool,
}

#[derive(serde::Deserialize)]
pub(super) struct PrivateFile {
    pub name: String,
    pub executable: bool,
}

pub fn pin(store: &str) -> Option<&'static Pin> {
    static PINS: std::sync::LazyLock<BTreeMap<String, Pin>> = std::sync::LazyLock::new(|| {
        serde_json::from_str(include_str!(
            "../../../../Sources/IrnBruInstallation/ReviewedCompletions.json"
        ))
        .expect("invalid embedded completion enrollments")
    });
    PINS.get(store)
}

fn destinations(name: &str) -> [String; 3] {
    [
        format!("etc/bash_completion.d/{name}"),
        format!("share/zsh/site-functions/_{name}"),
        format!("share/fish/vendor_completions.d/{name}.fish"),
    ]
}

impl Pin {
    fn outputs<'a>(&'a self, name: &str) -> impl Iterator<Item = (&'static str, String)> + 'a {
        SHELLS
            .into_iter()
            .zip(destinations(name))
            .filter(|(shell, _)| self.uses_shell(shell))
    }

    fn uses_shell(&self, shell: &str) -> bool {
        SHELLS.contains(&shell)
            && self
                .direct_shells
                .as_ref()
                .is_none_or(|list| list.iter().any(|item| item == shell))
    }

    pub(super) fn validate(&self, name: &str, model: &Value) -> std::result::Result<(), String> {
        let bin = format!("bin/{name}");
        let mut ops = if self.bundle.is_some() {
            vec![
                json!({"copy_tree":"*","to":"libexec"}),
                json!({"wrapper":self.binary,"to":bin}),
            ]
        } else if !self.libexec_files.is_empty() {
            let mut ops: Vec<_> = self
                .libexec_files
                .iter()
                .map(|f| json!({"copy":f.name,"to":format!("libexec/{}",f.name)}))
                .collect();
            ops.push(json!({"wrapper":self.binary,"to":bin}));
            ops
        } else {
            vec![json!({"copy":name,"to":bin})]
        };
        for (shell, to) in self.outputs(name) {
            let mut env = json!({});
            if self.direct_shells.is_none() {
                env["SHELL"] = shell.into();
            }
            if self.bun_install {
                env["BUN_INSTALL"] = "bin".into();
            }
            ops.push(json!({"run":self.binary,"args":[self.argument,shell],"env":env,"to":to}));
        }
        if model["commit"] != self.revision
            || model["formula_sha256"] != self.formula_sha256
            || model["version"] != self.version
            || model["sha256"] != self.sha256
            || model["url"] != self.url
            || model["operations"] != json!(ops)
        {
            return Err(format!(
                "{name} archive or completion operations require review"
            ));
        }
        Ok(())
    }
    pub(crate) fn notices(&self, name: &str) -> Vec<String> {
        self.outputs(name)
            .map(|(shell, to)| {
                format!(
                    "Run {}{}{} {} {shell} and save stdout to {to}.",
                    if self.bun_install {
                        "BUN_INSTALL=bin "
                    } else {
                        ""
                    },
                    if self.direct_shells.is_none() {
                        format!("SHELL={shell} ")
                    } else {
                        String::new()
                    },
                    self.binary,
                    self.argument
                )
            })
            .collect()
    }
}

struct Runner {
    child: Child,
    output: File,
}

impl Drop for Runner {
    fn drop(&mut self) {
        drop(self.child.stdin.take());
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[derive(Default)]
pub struct Commands {
    runners: BTreeMap<String, Vec<Runner>>,
    pub formulas: crate::tap::homebrew::Jobs,
}

impl Commands {
    pub fn start(&mut self, output: &Path, store: &str) -> Result<()> {
        if self.runners.contains_key(store) {
            return Ok(());
        }
        let output = std::path::absolute(output)?;
        let job = output
            .parent()
            .ok_or("missing job directory")?
            .canonicalize()?;
        let stage = job
            .join(output.file_name().ok_or("missing output name")?)
            .join(format!("prepare-{store}"));
        let mut runners = vec![];
        let spec = pin(store).ok_or("unreviewed completion command")?;
        for shell in SHELLS.into_iter().filter(|shell| spec.uses_shell(shell)) {
            let stdout = tempfile::tempfile_in(&job)?;
            let child = Command::new(std::env::current_exe()?)
                .arg("--tap-completion")
                .arg(store)
                .arg(&stage)
                .arg(shell)
                .current_dir("/")
                .env_clear()
                .stdin(Stdio::piped())
                .stdout(stdout.try_clone()?)
                .stderr(Stdio::null())
                .spawn()?;
            runners.push(Runner {
                child,
                output: stdout,
            });
        }
        self.runners.insert(store.to_owned(), runners);
        Ok(())
    }
}

// Only this trusted entry point runs outside the sandbox. Vendor code gets an
// empty stdin, a bounded stdout and a literal executable rule; it cannot fork.
pub fn child(args: Vec<String>) -> Result<()> {
    let [store, stage, shell] = args.as_slice() else {
        return Err("invalid completion request".into());
    };
    let spec = pin(store).ok_or("unreviewed completion command")?;
    if unsafe { libc::geteuid() == 0 || libc::getuid() != libc::geteuid() }
        || !spec.uses_shell(shell)
        || !Path::new(stage).is_absolute()
        || stage.contains(['"', '\\'])
        || stage.chars().any(char::is_control)
    {
        return Err("invalid completion sandbox inputs".into());
    }
    // This is a fresh single-threaded worker. Keep only the trigger, the
    // anonymous output file and /dev/null when crossing into vendor code.
    let limit = unsafe { libc::getdtablesize() };
    if limit < 3 {
        return Err("cannot determine open descriptor limit".into());
    }
    for fd in 3..limit {
        unsafe {
            libc::close(fd);
        }
    }
    let exe = Path::new(stage).join(&spec.binary);
    let scope = if let Some(bundle) = &spec.bundle {
        format!(
            "(subpath {})",
            serde_json::to_string(&Path::new(stage).join(bundle))?
        )
    } else {
        format!("(literal {})", serde_json::to_string(&exe)?)
    };
    let profile = include_str!("completion.sb")
        .replace("REVIEWED_READ_SCOPE", &scope)
        .replace("(param \"TOOL\")", &serde_json::to_string(&exe)?);
    crate::preparation_sandbox::apply(&CString::new(profile)?)?;
    let mut trigger = [0];
    std::io::stdin().read_exact(&mut trigger)?;
    if trigger != [1] {
        return Err("completion was not released".into());
    }
    for (resource, limit) in [
        (libc::RLIMIT_FSIZE, 2 * 1024 * 1024),
        (libc::RLIMIT_CPU, 10),
    ] {
        if unsafe {
            libc::setrlimit(
                resource,
                &libc::rlimit {
                    rlim_cur: limit,
                    rlim_max: limit,
                },
            )
        } != 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
    }
    let mut digest = Sha256::new();
    let mut file = File::open(&exe)?;
    let mut buf = [0; 65536];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        digest.update(&buf[..n]);
    }
    drop(file);
    if hex(&digest.finalize()) != spec.binary_sha256 {
        return Err("unexpected completion executable".into());
    }
    let mut cmd = Command::new(exe);
    cmd.env_clear();
    if spec.bun_install {
        cmd.env("BUN_INSTALL", Path::new(stage).join("bin"));
    }
    if spec.direct_shells.is_none() {
        cmd.env("SHELL", shell);
    }
    Err(cmd
        .args([&spec.argument, shell])
        .env("HOME", "/var/empty")
        .exec()
        .into())
}

impl Commands {
    pub(super) fn generate(&mut self, tap: &super::TapFormula, stage: &Path) -> Result<()> {
        let runners = self
            .runners
            .remove(tap.store)
            .ok_or("completion runners unavailable")?;
        let spec = pin(tap.store).ok_or("unreviewed completion command")?;
        for ((shell, to), mut runner) in spec.outputs(tap.name).zip(runners) {
            runner
                .child
                .stdin
                .take()
                .ok_or("missing completion pipe")?
                .write_all(&[1])?;
            let deadline = Instant::now() + Duration::from_secs(20);
            loop {
                crate::cancel::check()?;
                if let Some(status) = runner.child.try_wait()? {
                    if !status.success() {
                        return Err(format!("{shell} completion failed ({status})").into());
                    }
                    break;
                }
                if Instant::now() >= deadline {
                    return Err(format!("{shell} completion timed out").into());
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            let size = runner.output.metadata()?.len();
            if !(1..=2 * 1024 * 1024).contains(&size) {
                return Err("invalid completion output length".into());
            }
            runner.output.rewind()?;
            let dest = stage.join(to);
            fs::create_dir_all(dest.parent().unwrap())?;
            std::io::copy(&mut runner.output, &mut File::create_new(dest)?)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn direct_invocations_bind_the_shell_subset_and_inherited_environment() {
        let tap = super::super::by_qualified("weaveworks/tap/eksctl").unwrap();
        let pin = super::pin(tap.store).unwrap();
        let model = tap.resolve().unwrap();
        pin.validate(tap.name, model).unwrap();
        assert!(!pin.uses_shell("fish"));
        let mut changed = model.clone();
        changed["operations"][1]["env"] = serde_json::json!({"SHELL": "bash"});
        assert!(pin.validate(tap.name, &changed).is_err());
    }

    #[test]
    fn command_enrollment_binds_artifact_and_every_shell_operation() {
        for name in ["orchard", "tart", "tunnel-client"] {
            let tap = super::super::by_qualified(&format!("openai/tools/{name}")).unwrap();
            let model = tap.resolve().unwrap();
            let pin = super::pin(tap.store).unwrap();
            pin.validate(name, model).unwrap();
            for field in ["formula_sha256", "sha256", "url", "commit", "version"] {
                let mut changed = model.clone();
                changed[field] = "changed".into();
                assert!(pin.validate(name, &changed).is_err(), "{field}");
            }
            for op in ["run", "args", "env", "to"] {
                let mut changed = model.clone();
                changed["operations"]
                    .as_array_mut()
                    .unwrap()
                    .last_mut()
                    .unwrap()[op] = "changed".into();
                assert!(pin.validate(name, &changed).is_err(), "{op}");
            }
        }
    }
}
