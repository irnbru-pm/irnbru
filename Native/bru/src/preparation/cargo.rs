use super::{Identity, Result, hash, manifest};
use crate::cargo_tool::{REGISTRY, Request, version};
use serde_json::Value;
use std::{
    fs,
    io::{BufRead, Read, Write},
    os::unix::{io::AsRawFd, process::CommandExt},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
};

// Start the offline companion before the download worker enters its sandbox.
// The companion waits for the fetched source path on stdin.
pub fn start_compiler(work: &Path) -> Result<Option<Child>> {
    let request: Request =
        serde_json::from_reader(fs::File::open(work.join("cargo-request.json"))?)?;
    request.validate()?;
    if request.binstall && !request.fallback {
        return Ok(None);
    }
    Ok(Some(
        Command::new(std::env::current_exe()?)
            .arg("--cargo-offline")
            .arg(work)
            .stdin(Stdio::piped())
            .spawn()?,
    ))
}

pub fn prepare_job(work: &Path, names: &[String], mut compiler: Option<Child>) -> Result<()> {
    let mut request: Request =
        serde_json::from_reader(fs::File::open(work.join("cargo-request.json"))?)?;
    request.validate()?;
    let name = request.store_name();
    if names != [name.as_str()] {
        return Err("Cargo request identity mismatch".into());
    }
    let toolchain = request.toolchain()?;
    let home = work.join("cargo-home");
    let stage = work.join("cargo-install");
    let output = work.join("output");
    let command = |program: &Path| cargo_command(program, work, &toolchain);
    // A failed binary attempt must not contribute files to the source install.
    let binary_stage = work.join("binstall-install");
    let binary_notice = if request.binstall {
        match binstall(
            &request,
            work,
            &toolchain,
            &binary_stage,
            &std::env::current_exe()?,
        )? {
            Binstall::Binary(notice) => Some(notice),
            Binstall::Source(version) => {
                eprintln!("Building {} v{version} from source offline…", request.name);
                request.version = Some(version);
                None
            }
        }
    } else {
        None
    };
    let binary = binary_notice.is_some();
    let notice = if let Some(notice) = binary_notice {
        // No source build was requested. Close the idle companion's input.
        if let Some(mut worker) = compiler.take() {
            worker.wait()?;
        }
        notice
    } else {
        let spec = crate_spec(&request);
        let cargo = toolchain.join("bin/cargo");
        run(
            command(&cargo)?.args(["info", "--registry", "crates-io", &spec]),
            "could not resolve the crates.io package",
        )?;
        let source = source_manifest(&home, &request)?;
        let mut fetch = command(&cargo)?;
        fetch
            .args([
                "fetch",
                "--target",
                crate::rustup::host(),
                "--manifest-path",
            ])
            .arg(&source);
        if request.locked {
            fetch.arg("--locked");
        }
        run(&mut fetch, "could not fetch Cargo dependencies")?;
        let compiler = compiler.as_mut().ok_or("missing offline Cargo worker")?;
        serde_json::to_writer(
            compiler.stdin.take().ok_or("missing offline Cargo input")?,
            &source,
        )?;
        if !compiler.wait()?.success() {
            return Err("Cargo could not build the crate in the offline sandbox".into());
        }
        format!(
            "Built from crates.io using Bru’s {} Rust toolchain. Build scripts and procedural macros ran offline.",
            request.channel
        )
    };

    let stage = if binary { binary_stage } else { stage };
    let metadata: Value = serde_json::from_reader(fs::File::open(stage.join(".crates2.json"))?)?;
    let (resolved, bins) = installed_crate(&metadata, &request)?;
    let tree = work.join("distribution");
    fs::create_dir(&tree)?;
    fs::rename(stage.join("bin"), tree.join("bin"))?;
    let mut prepared = manifest(&tree, "{}")?;
    if prepared.entries.len() != bins.len() + 1
        || bins.iter().any(|bin| {
            !prepared.entries.iter().any(|entry| {
                entry.path == format!("bin/{bin}")
                    && entry.kind == "file"
                    && entry.executable == Some(true)
            })
        })
    {
        return Err("Cargo produced unexpected executable files".into());
    }
    let digest = hash(&serde_json::to_vec(&prepared.entries)?);
    prepared.identity = serde_json::to_string(&Identity {
        recipe: "cargo-tool-v1".into(),
        name: name.clone(),
        version: resolved.into(),
        bottle_url: format!("{REGISTRY}{}", request.name),
        bottle_tag: if binary { "binstall" } else { "cargo" }.into(),
        bottle_digest: digest.clone(),
        version_scheme: None,
        metadata_digest: hash(notice.as_bytes()),
        preparation_digest: Some(digest),
        dependencies: vec![],
        preparation_notices: vec![notice],
        formula_review: None,
        service: None,
        tap_metadata: None,
        tap_conflicts: vec![],
        cask_binaries: None,
        keg_only: false,
        postgresql_links: None,
    })?;
    let generation = hash(prepared.identity.as_bytes());
    let rack = output.join("pkg").join(&name);
    fs::create_dir_all(&rack)?;
    fs::rename(tree, rack.join(&generation))?;
    fs::write(
        rack.join(format!("{generation}.json")),
        serde_json::to_vec(&prepared)?,
    )?;
    fs::write(
        output.join("plan.json"),
        serde_json::to_vec(&serde_json::json!({
            "format":1, "requested":names, "generations":{name:generation}
        }))?,
    )?;
    Ok(())
}

fn crate_spec(request: &Request) -> String {
    request.version.as_ref().map_or_else(
        || request.name.clone(),
        |value| format!("{}@{value}", request.name),
    )
}

enum Binstall {
    Binary(String),
    Source(String),
}

fn binstall(
    request: &Request,
    work: &Path,
    toolchain: &Path,
    stage: &Path,
    shim: &Path,
) -> Result<Binstall> {
    let program = request.binstall_binary()?;
    let mut child = cargo_command(&program, work, toolchain)?;
    child
        .args([
            "--no-confirm",
            "--no-discover-github-token",
            "--disable-telemetry",
            "--strategies",
            if request.fallback {
                "crate-meta-data,compile"
            } else {
                "crate-meta-data"
            },
            "--json-output",
            "--dns",
            "system",
            "--targets",
            crate::rustup::host(),
            "--root",
        ])
        .arg(stage);
    if request.signed {
        child.arg("--only-signed");
    }
    child.arg(crate_spec(request));
    let (result, fallback) = if request.fallback {
        // Resolve via Binstall, but never let a PATH lookup start real Cargo here.
        child
            .env("CARGO_HOME", work.join("binstall-home"))
            .env("PATH", work.join("no-tools"));
        run_with_shim(child, shim)?
    } else {
        (child.output()?, Vec::new())
    };
    if !result.status.success() {
        std::io::stderr().write_all(&result.stderr)?;
        std::io::stdout().write_all(&result.stdout)?;
        return Err("cargo-binstall could not prepare a publisher release for this crate".into());
    }
    if !fallback.is_empty() {
        return Ok(Binstall::Source(fallback_version(
            &fallback, request, stage,
        )?));
    }
    let events = [&result.stdout, &result.stderr]
        .into_iter()
        .flat_map(|bytes| bytes.split(|b| *b == b'\n'))
        .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
        .collect::<Vec<_>>();
    let origins = events
        .iter()
        .filter_map(|event| {
            let message = event["fields"]["message"].as_str()?;
            let prefix = format!("The package {} v", request.name);
            let (_, host) = message
                .strip_prefix(&prefix)?
                .split_once(" has been downloaded from ")?;
            (host.len() <= 253
                && host.contains('.')
                && host
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b".-".contains(&b)))
            .then(|| host.to_owned())
        })
        .collect::<std::collections::BTreeSet<_>>();
    let [host]: [String; 1] = origins
        .into_iter()
        .collect::<Vec<_>>()
        .try_into()
        .map_err(|_| "could not identify the cargo-binstall release origin")?;
    let policy = if request.signed {
        "Publisher signature verified."
    } else {
        "Publisher signature verification was optional."
    };
    let mode = if request.fallback {
        ""
    } else {
        " Source compilation was disabled."
    };
    Ok(Binstall::Binary(format!(
        "Publisher release from {host}. {policy}{mode}"
    )))
}

// Only the Binstall subprocess and its Cargo shim inherit the write end.
// Keep the single message below the pipe capacity so we can wait before reading.
const MAX_HANDOFF: usize = 4096;
const HANDOFF_FD: libc::c_int = 3;

fn run_with_shim(mut child: Command, shim: &Path) -> Result<(std::process::Output, Vec<u8>)> {
    let (reader, writer) = std::io::pipe()?;
    child.env("CARGO", shim).env("IRNBRU_CARGO_SHIM", "1");
    let fd = writer.as_raw_fd();
    // SAFETY: the writer stays alive through spawn. Only async-signal-safe
    // descriptor and signal operations run between fork and exec.
    unsafe {
        child.pre_exec(move || {
            // The installer can inherit a blocked SIGCHLD. Binstall needs it
            // to wake its async waiter when the fallback shim exits.
            let mut mask = 0;
            libc::sigaddset(&mut mask, libc::SIGCHLD);
            if libc::sigprocmask(libc::SIG_UNBLOCK, &mask, std::ptr::null_mut()) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            if libc::dup2(fd, HANDOFF_FD) == -1 || libc::fcntl(HANDOFF_FD, libc::F_SETFD, 0) == -1 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let result = child.output()?;
    drop(writer);
    let mut message = Vec::new();
    reader
        .take(MAX_HANDOFF as u64 + 1)
        .read_to_end(&mut message)?;
    Ok((result, message))
}

// Invoked as CARGO by Binstall. Never run a build in the download sandbox.
pub fn cargo_shim(args: &[String]) -> Result<()> {
    let message = serde_json::to_vec(args)?;
    if message.len() > MAX_HANDOFF || args.first().map(String::as_str) != Some("install") {
        return Err("unexpected cargo-binstall fallback invocation".into());
    }
    // SAFETY: write borrows the live byte slice and fails if the pipe is absent.
    if unsafe { libc::write(HANDOFF_FD, message.as_ptr().cast(), message.len()) }
        != message.len() as isize
    {
        return Err("could not send Cargo fallback request".into());
    }
    Ok(())
}

fn fallback_version(message: &[u8], request: &Request, stage: &Path) -> Result<String> {
    let args: Vec<String> = serde_json::from_slice(message)?;
    if let [
        command,
        name,
        flag,
        resolved,
        target_flag,
        target,
        root_flag,
        root,
    ] = args.as_slice()
        && command == "install"
        && name == &request.name
        && flag == "--version"
        && version(resolved)
        && request.version.as_ref().is_none_or(|pin| pin == resolved)
        && target_flag == "--target"
        && target == crate::rustup::host()
        && root_flag == "--root"
        && Path::new(root) == stage
    {
        return Ok(resolved.clone());
    }
    Err("unexpected cargo-binstall fallback request".into())
}

pub fn compile_job(work: &Path) -> Result<()> {
    crate::preparation_sandbox::enter_offline(work)?;
    let request: Request =
        serde_json::from_reader(fs::File::open(work.join("cargo-request.json"))?)?;
    if request.binstall && !request.fallback {
        return Err("invalid source compilation request".into());
    }
    let toolchain = request.toolchain()?;
    let mut input = std::io::stdin().lock();
    // Preparation failed before the parent could send a manifest.
    if input.fill_buf()?.is_empty() {
        return Ok(());
    }
    let source: PathBuf = serde_json::from_reader(input.take(8192))?;
    let registry = work.join("cargo-home/registry/src");
    if source.canonicalize()? != source
        || source.strip_prefix(&registry)?.components().count() != 3
        || !source.ends_with("Cargo.toml")
    {
        return Err("invalid fetched Cargo source".into());
    }
    let root = source.parent().ok_or("missing Cargo source directory")?;
    run(
        cargo_command(&toolchain.join("bin/cargo"), work, &toolchain)?
            .args(["install", "--offline", "--locked", "--path"])
            .arg(root)
            .arg("--root")
            .arg(work.join("cargo-install")),
        "Cargo compilation failed",
    )
}

fn cargo_command(program: &Path, work: &Path, toolchain: &Path) -> Result<Command> {
    let path = std::env::join_paths([
        toolchain.join("bin"),
        PathBuf::from("/Library/Developer/CommandLineTools/usr/bin"),
        PathBuf::from("/usr/bin"),
        PathBuf::from("/bin"),
    ])?;
    let mut child = Command::new(program);
    child
        .env_clear()
        .env("HOME", work)
        .env("TMPDIR", work)
        .env("PATH", &path)
        .env("CARGO_HOME", work.join("cargo-home"))
        .env("CARGO_TARGET_DIR", work.join("cargo-target"))
        .env("CARGO_TERM_COLOR", "never")
        .env("CARGO_NET_GIT_FETCH_WITH_CLI", "false")
        .env(
            "CARGO_HTTP_SSL_CAINFO",
            "/opt/bru/etc/ca-certificates/cert.pem",
        )
        .env(
            "SDKROOT",
            "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk",
        )
        .env("DEVELOPER_DIR", "/Library/Developer/CommandLineTools")
        .env("CC", "/Library/Developer/CommandLineTools/usr/bin/clang")
        .env("CXX", "/Library/Developer/CommandLineTools/usr/bin/clang++")
        .current_dir(work)
        .stdin(Stdio::null());
    Ok(child)
}

fn run(command: &mut Command, error: &str) -> Result<()> {
    if command.status()?.success() {
        return Ok(());
    }
    Err(error.to_owned().into())
}

fn source_manifest(home: &Path, request: &Request) -> Result<PathBuf> {
    let mut sources = fs::read_dir(home.join("registry/src"))?;
    let registry = sources.next().ok_or("missing Cargo registry source")??;
    if sources.next().is_some() || !registry.file_type()?.is_dir() {
        return Err("unexpected Cargo registry sources".into());
    }
    let mut entries = fs::read_dir(registry.path())?;
    let entry = entries.next().ok_or("missing Cargo package source")??;
    if entries.next().is_some() || !entry.file_type()?.is_dir() {
        return Err("unexpected Cargo package sources".into());
    }
    let manifest = entry.path().join("Cargo.toml");
    #[derive(serde::Deserialize)]
    struct Manifest {
        package: Package,
    }
    #[derive(serde::Deserialize)]
    struct Package {
        name: String,
        version: String,
    }
    let Manifest { package } = toml::from_str(&fs::read_to_string(&manifest)?)?;
    if package.name != request.name
        || !version(&package.version)
        || request
            .version
            .as_ref()
            .is_some_and(|v| v != &package.version)
    {
        return Err("Cargo resolved a different crate".into());
    }
    Ok(manifest)
}

fn installed_crate<'a>(metadata: &'a Value, request: &Request) -> Result<(&'a str, Vec<&'a str>)> {
    let installs = metadata["installs"]
        .as_object()
        .ok_or("missing Cargo install metadata")?;
    let (identity, details) = installs
        .iter()
        .next()
        .filter(|_| installs.len() == 1)
        .ok_or("expected one installed crate")?;
    let mut parts = identity.splitn(3, ' ');
    let resolved = parts
        .nth(1)
        .filter(|v| version(v))
        .ok_or("invalid installed Cargo version")?;
    if !identity.starts_with(&format!("{} ", request.name))
        || request.version.as_deref().is_some_and(|v| v != resolved)
    {
        return Err("Cargo installed a different crate".into());
    }
    let bins = details["bins"]
        .as_array()
        .ok_or("missing Cargo executables")?
        .iter()
        .map(|bin| {
            bin.as_str()
                .filter(|name| !name.contains('/') && crate::catalog::component(name).is_ok())
        })
        .collect::<Option<Vec<_>>>()
        .filter(|bins| !bins.is_empty())
        .ok_or("invalid Cargo executables")?;
    Ok((resolved, bins))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binstall_can_reap_the_shim() -> Result<()> {
        // Re-enter this test as the subprocess to inspect the mask after exec.
        if std::env::var_os("IRNBRU_CARGO_SHIM").is_some() {
            let mut mask = 0;
            unsafe {
                assert_eq!(
                    libc::pthread_sigmask(libc::SIG_BLOCK, std::ptr::null(), &mut mask),
                    0
                );
                assert_eq!(libc::sigismember(&mask, libc::SIGCHLD), 0);
            }
            return Ok(());
        }
        let exe = std::env::current_exe()?;
        let mut child = Command::new(&exe);
        child.arg("binstall_can_reap_the_shim");
        // Simulate the installer thread without changing the test runner's mask.
        unsafe {
            child.pre_exec(|| {
                let mut mask = 0;
                libc::sigaddset(&mut mask, libc::SIGCHLD);
                if libc::sigprocmask(libc::SIG_BLOCK, &mask, std::ptr::null_mut()) != 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
        let (result, _) = run_with_shim(child, &exe)?;
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stdout)
        );
        Ok(())
    }

    #[test]
    fn validates_binstall_handoff_before_fetching_source() -> Result<()> {
        let mut request = Request {
            channel: "stable".into(),
            name: "hyperfine".into(),
            version: None,
            binstall: true,
            fallback: true,
            locked: false,
            signed: false,
        };
        let stage = Path::new("/job/binstall-install");
        let args = [
            "install",
            "hyperfine",
            "--version",
            "1.0.0",
            "--target",
            crate::rustup::host(),
            "--root",
            "/job/binstall-install",
        ];
        let message = serde_json::to_vec(&args)?;
        assert_eq!(fallback_version(&message, &request, stage)?, "1.0.0");
        for (index, value) in [
            (0, "build"),
            (1, "other"),
            (2, "--git"),
            (3, "latest"),
            (5, "other-target"),
            (7, "/other"),
        ] {
            let mut changed = args;
            changed[index] = value;
            assert!(fallback_version(&serde_json::to_vec(&changed)?, &request, stage).is_err());
        }
        assert!(
            fallback_version(
                &[message.clone(), message.clone()].concat(),
                &request,
                stage
            )
            .is_err()
        );
        request.version = Some("2.0.0".into());
        assert!(fallback_version(&message, &request, stage).is_err());
        request.signed = true;
        assert!(request.validate().is_err());
        Ok(())
    }

    #[test]
    #[ignore = "requires network, Bru cargo-binstall and a built bru-prepare"]
    fn real_binstall_handoff() -> Result<()> {
        let work = tempfile::tempdir()?;
        let work = work.path().canonicalize()?;
        let stage = work.join("binstall-install");
        let shim = PathBuf::from(std::env::var_os("BRU_TEST_PREPARE").unwrap()).canonicalize()?;
        let mut request = Request {
            channel: "stable".into(),
            name: "hyperfine".into(),
            version: Some("1.0.0".into()),
            binstall: true,
            fallback: true,
            locked: false,
            signed: false,
        };
        let result = binstall(&request, &work, &work, &stage, &shim)?;
        assert!(matches!(result, Binstall::Source(v) if v == "1.0.0"));
        assert!(!stage.join("bin/hyperfine").exists());
        request.fallback = false;
        assert!(binstall(&request, &work, &work, &stage, &shim).is_err());
        request.version = Some("2.0.0".into());
        request.fallback = true;
        let result = binstall(&request, &work, &work, &stage, &shim)?;
        assert!(matches!(result, Binstall::Binary(_)));
        assert!(stage.join("bin/hyperfine").is_file());
        Ok(())
    }

    #[test]
    fn validates_generated_source_manifest() -> Result<()> {
        let home = tempfile::tempdir()?;
        let source = home
            .path()
            .join("registry/src/index.crates.io-test/hyperfine-2.0.0");
        fs::create_dir_all(&source)?;
        let manifest = source.join("Cargo.toml");
        fs::write(
            &manifest,
            r#"# THIS FILE IS AUTOMATICALLY GENERATED BY CARGO

[package]
name = "hyperfine"
version = "2.0.0"

[[bin]]
name = "hyperfine"
"#,
        )?;
        let mut request = Request {
            channel: "stable".into(),
            name: "hyperfine".into(),
            version: None,
            binstall: false,
            fallback: false,
            locked: false,
            signed: false,
        };
        assert_eq!(source_manifest(home.path(), &request)?, manifest);
        request.version = Some("1.0.0".into());
        assert!(source_manifest(home.path(), &request).is_err());
        request.version = Some("2.0.0".into());
        request.name = "other".into();
        assert!(source_manifest(home.path(), &request).is_err());
        fs::write(&manifest, "[package]")?;
        assert!(source_manifest(home.path(), &request).is_err());
        Ok(())
    }

    #[test]
    fn validates_resolved_crate_and_multiple_executables() {
        let request = Request {
            channel: "stable".into(),
            name: "example".into(),
            version: None,
            binstall: false,
            fallback: false,
            locked: false,
            signed: false,
        };
        let metadata = serde_json::json!({"installs":{"example 1.2.3 (path+file:///temp)":{"bins":["one","two"]}}});
        assert_eq!(
            installed_crate(&metadata, &request).unwrap(),
            ("1.2.3", vec!["one", "two"])
        );
        let substituted = Request {
            version: Some("2.0.0".into()),
            ..request
        };
        assert!(installed_crate(&metadata, &substituted).is_err());
    }
}
