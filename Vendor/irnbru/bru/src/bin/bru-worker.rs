use serde::Deserialize;
use std::path::PathBuf;
use zb_io::installer::post_install::{PostInstallContext, run_steps};

#[derive(Deserialize)]
struct Request {
    prefix: PathBuf,
    name: String,
    version: String,
    stable: String,
    scratch: PathBuf,
    steps: serde_json::Value,
    #[serde(default)]
    official_core: bool,
}

fn main() {
    if let Err(e) = run() {
        eprintln!("post-install: {e}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    // This executable is never setuid. The parent drops both real and saved
    // caller identities before launching it. Direct callers gain no authority.
    unsafe {
        if libc::getuid() == 0
            || libc::getuid() != libc::geteuid()
            || libc::getgid() != libc::getegid()
        {
            return Err("worker requires an unprivileged, non-setuid identity".into());
        }
    }
    if std::env::args().nth(1).as_deref() == Some("--service") {
        use std::io::Read;
        let mut bytes = Vec::new();
        std::io::stdin()
            .take(2 * 1024 * 1024)
            .read_to_end(&mut bytes)?;
        let request = serde_json::from_slice(&bytes)?;
        return bru::services::user_worker(request);
    }
    let input = std::env::args_os().nth(1).ok_or("missing request")?;
    let request: Request = serde_json::from_slice(&std::fs::read(input)?)?;
    bru::catalog::component(&request.name)?;
    bru::catalog::component(&request.version)?;
    let keg = request
        .prefix
        .join("pkg")
        .join(&request.name)
        .join(&request.version);
    let sandbox = if request.official_core {
        bru::sandbox::HookSandbox::for_official_core(&request.prefix, &keg, &request.scratch)?
    } else {
        bru::sandbox::HookSandbox::new(&request.prefix, &keg, &request.scratch)?
    };
    let steps: Vec<zb_core::PostInstallStep> = serde_json::from_value(request.steps)?;
    let context = PostInstallContext {
        prefix: request.prefix.clone(),
        cellar: request.prefix.join("pkg"),
        name: request.name,
        version: request.stable,
        keg,
        temp: request.scratch.clone(),
        cache: request.scratch,
    };
    sandbox.enter()?;
    match run_steps(&context, &steps) {
        Ok(notices) => {
            for notice in notices {
                println!("{notice}");
            }
        }
        Err(e) => return Err(e.to_string().into()),
    }
    Ok(())
}
