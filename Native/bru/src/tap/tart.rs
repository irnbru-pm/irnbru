//! Reviewed Tart completion invocations. Each child enters its own sandbox before
//! the networked preparation worker starts. Its private pipe gates vendor exec.
use super::{Result, copy_binary, hex};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeSet,
    ffi::CString,
    fs::{self, File, Permissions},
    io::{Read, Seek, Write},
    os::unix::{fs::PermissionsExt, process::CommandExt},
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

const BIN: &str = "libexec/tart.app/Contents/MacOS/tart";
const ARG: &str = "--generate-completion-script";
const SHELLS: [(&str, &str); 3] = [
    ("bash", "etc/bash_completion.d/tart"),
    ("zsh", "share/zsh/site-functions/_tart"),
    ("fish", "share/fish/vendor_completions.d/tart.fish"),
];
const ARCHIVE: &str = "a95dda214b5f676298430d665a8174992e6b300dd20c653385b60481ae819ddf";
const EXE_HASH: &str = "5e079375399baeee828b053bc64fac0238a801cc0b5254344b4bc0c8a0626e69";
const MEMBERS: [&str; 7] = [
    "LICENSE",
    "tart.app/Contents/Info.plist",
    "tart.app/Contents/Resources/Assets.car",
    "tart.app/Contents/Resources/UPW Tart.icns",
    "tart.app/Contents/_CodeSignature/CodeResources",
    "tart.app/Contents/embedded.provisionprofile",
    "tart.app/Contents/MacOS/tart",
];

pub(super) fn validate(model: &Value) -> std::result::Result<(), String> {
    let mut ops = vec![
        json!({"copy_tree":"*", "to":"libexec"}),
        json!({"wrapper":BIN,"to":"bin/tart"}),
    ];
    for (shell, to) in SHELLS {
        ops.push(json!({"run":BIN,"args":[ARG,shell],"env":{"SHELL":shell},"to":to}));
    }
    if model["version"] != "2.42.0"
        || model["sha256"] != ARCHIVE
        || model["operations"] != json!(ops)
    {
        return Err("Tart archive or completion operations require review".into());
    }
    Ok(())
}

pub(crate) fn notices() -> impl Iterator<Item = String> {
    SHELLS.into_iter().map(|(shell, to)| {
        format!("Run SHELL={shell} {BIN} {ARG} {shell} and save stdout to {to}.")
    })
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
pub struct Commands(Vec<Runner>);

impl Commands {
    pub fn start(output: &Path) -> Result<Self> {
        let output = std::path::absolute(output)?;
        let job = output
            .parent()
            .ok_or("missing job directory")?
            .canonicalize()?;
        let stage = job
            .join(output.file_name().ok_or("missing output name")?)
            .join("prepare-tap.openai.tart");
        let mut runners = vec![];
        for (shell, _) in SHELLS {
            let stdout = tempfile::tempfile_in(&job)?;
            let child = Command::new(std::env::current_exe()?)
                .arg("--tart-completion")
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
        Ok(Self(runners))
    }
}

// Only this trusted entry point runs outside the sandbox. Vendor code gets an
// empty stdin, a bounded stdout and a literal executable rule; it cannot fork.
pub fn child(args: Vec<String>) -> Result<()> {
    let [stage, shell] = args.as_slice() else {
        return Err("invalid completion request".into());
    };
    if unsafe { libc::geteuid() == 0 || libc::getuid() != libc::geteuid() }
        || !SHELLS.iter().any(|(s, _)| s == shell)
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
    let exe = Path::new(stage).join(BIN);
    let profile = include_str!("tart.sb")
        .replace("(param \"APP\")", &format!("\"{stage}/libexec/tart.app\""))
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
    if hex(&digest.finalize()) != EXE_HASH {
        return Err("unexpected completion executable".into());
    }
    Err(Command::new(exe)
        .args([ARG, shell])
        .env_clear()
        .env("SHELL", shell)
        .env("HOME", "/var/empty")
        .exec()
        .into())
}

pub(super) fn install(download: File, stage: &Path, commands: &mut Commands) -> Result<()> {
    if commands.0.len() != SHELLS.len() {
        return Err("completion runners unavailable".into());
    }
    let mut remaining = BTreeSet::from(MEMBERS);
    let mut total = 0u64;
    for member in tar::Archive::new(flate2::read::GzDecoder::new(download))
        .entries()?
        .raw(true)
    {
        let member = member?;
        let bytes = member.path_bytes();
        let path = std::str::from_utf8(&bytes)?;
        if !member.header().entry_type().is_file() || !remaining.remove(path) {
            return Err("unexpected Tart archive member".into());
        }
        let dest = stage.join("libexec").join(path);
        let executable = dest == stage.join(BIN);
        let mode = if executable { 0o755 } else { 0o644 };
        let size = member.size();
        total = total.checked_add(size).ok_or("archive size overflow")?;
        if member.header().mode()? & 0o7777 != mode || total > 256 * 1024 * 1024 {
            return Err("unexpected Tart archive size or mode".into());
        }
        fs::create_dir_all(dest.parent().unwrap())?;
        let mut file = File::create_new(dest)?;
        copy_binary(member, size, &mut file)?;
        file.set_permissions(Permissions::from_mode(mode))?;
    }
    if !remaining.is_empty() {
        return Err("incomplete Tart release".into());
    }
    fs::create_dir(stage.join("bin"))?;
    let mut wrapper = File::create_new(stage.join("bin/tart"))?;
    writeln!(
        wrapper,
        "#!/bin/bash\nexec \"/opt/bru/opt/tap.openai.tart/{BIN}\" \"$@\""
    )?;
    wrapper.set_permissions(Permissions::from_mode(0o755))?;
    for ((shell, to), mut runner) in SHELLS.into_iter().zip(commands.0.drain(..)) {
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
