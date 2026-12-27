use super::{Identity, Result, hash, manifest};
use crate::cargo_tool::{REGISTRY, Request, version};
use serde_json::Value;
use std::{
    fs,
    io::{BufRead, Read, Write},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
};

// Start the offline companion before the download worker enters its sandbox.
// The companion waits for the fetched source path on stdin.
pub fn start_compiler(work: &Path) -> Result<Option<Child>> {
    let request: Request =
        serde_json::from_reader(fs::File::open(work.join("cargo-request.json"))?)?;
    request.validate()?;
    if request.binstall {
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
    let request: Request =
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
    let spec = request.version.as_ref().map_or_else(
        || request.name.clone(),
        |value| format!("{}@{value}", request.name),
    );

    let notice = if request.binstall {
        let program = request.binstall_binary()?;
        let mut child = command(&program)?;
        child
            .args([
                "--no-confirm",
                "--no-discover-github-token",
                "--disable-telemetry",
                "--strategies",
                "crate-meta-data",
                "--json-output",
                "--dns",
                "system",
                "--targets",
                crate::rustup::host(),
                "--root",
            ])
            .arg(&stage);
        if request.signed {
            child.arg("--only-signed");
        }
        let result = child.arg(&spec).output()?;
        if !result.status.success() {
            std::io::stderr().write_all(&result.stderr)?;
            std::io::stdout().write_all(&result.stdout)?;
            return Err(
                "cargo-binstall could not prepare a publisher release for this crate".into(),
            );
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
        format!("Publisher release from {host}. {policy} Source compilation was disabled.")
    } else {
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
        bottle_tag: if request.binstall {
            "binstall"
        } else {
            "cargo"
        }
        .into(),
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

pub fn compile_job(work: &Path) -> Result<()> {
    crate::preparation_sandbox::enter_offline(work)?;
    let request: Request =
        serde_json::from_reader(fs::File::open(work.join("cargo-request.json"))?)?;
    if request.binstall {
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
