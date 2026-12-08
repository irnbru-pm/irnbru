use super::{Identity, Result, hash, manifest_with_limit};
use crate::rustup::{self, Record, Request};
use std::{
    collections::BTreeSet,
    fs,
    path::Path,
    process::{Command, Stdio},
};

pub(super) fn prepare(req: Request, names: &[String], output: &Path) -> Result<()> {
    let active = rustup::root(&rustup::channel(&req.channel)?);
    prepare_using(req, names, output, Path::new(rustup::MANAGER), &active)
}

fn prepare_using(
    req: Request,
    names: &[String],
    output: &Path,
    manager: &Path,
    active: &Path,
) -> Result<()> {
    let channel = rustup::channel(&req.channel)?;
    let name = format!("rustup.{channel}");
    if names != [name.as_str()] {
        return Err("Rust request identity mismatch".into());
    }
    let work = output.parent().ok_or("missing Rust workspace")?;
    let home = work.join("rustup");
    let host = rustup::host();
    let previous = if active.try_exists()? {
        Some(Record::read(active)?)
    } else {
        None
    };
    let editing = matches!(req.action.as_str(), "add" | "remove");
    if editing && previous.is_none() {
        return Err("install the toolchain before changing components".into());
    }
    let profile = req
        .profile
        .as_deref()
        .or(previous.as_ref().map(|r| r.profile.as_str()))
        .unwrap_or("minimal");
    let mut components = previous
        .as_ref()
        .map(|r| r.components.clone())
        .unwrap_or_default();
    let mut targets = previous
        .as_ref()
        .map(|r| r.targets.clone())
        .unwrap_or_default();
    for (set, change) in [
        (&mut components, &req.components),
        (&mut targets, &req.targets),
    ] {
        for value in change {
            if req.action == "remove" {
                if !set.remove(value) {
                    return Err(format!("{value} is not installed").into());
                }
            } else {
                set.insert(value.clone());
            }
        }
    }
    let selector = if editing && ["stable", "beta", "nightly"].contains(&channel.as_str()) {
        format!("{}-{}", channel, previous.as_ref().unwrap().date)
    } else if editing && channel.split('.').count() == 2 && !channel.contains('-') {
        previous.as_ref().unwrap().version.clone()
    } else {
        channel.clone()
    };
    let qualified = format!("{selector}-{host}");
    let mut cmd = Command::new(fs::canonicalize(manager)?);
    cmd.env_clear()
        .env("HOME", work)
        .env("TMPDIR", work)
        .env("CARGO_HOME", work.join("cargo"))
        .env("RUSTUP_HOME", &home)
        .env("RUSTUP_DIST_SERVER", "https://static.rust-lang.org")
        .env("RUSTUP_IO_THREADS", "1")
        .env("RUSTUP_UNPACK_RAM", "268435456")
        .current_dir(work)
        .stdin(Stdio::null())
        .args([
            "toolchain",
            "install",
            &qualified,
            "--no-self-update",
            "--profile",
            if previous.is_some() && req.profile.is_none() {
                "minimal"
            } else {
                profile
            },
        ]);
    for c in components {
        cmd.args(["--component", &c]);
    }
    for t in targets {
        cmd.args(["--target", &t]);
    }
    if !cmd.status()?.success() {
        return Err("rustup preparation failed".into());
    }
    let tree = home.join("toolchains").join(&qualified);
    let lib = tree.join("lib/rustlib");
    let metadata = fs::read_to_string(lib.join("multirust-channel-manifest.toml"))?;
    let dist: toml::Value = toml::from_str(&metadata)?;
    let date = dist["date"]
        .as_str()
        .ok_or("missing release date")?
        .to_owned();
    let version = dist["pkg"]["rustc"]["version"]
        .as_str()
        .and_then(|s| s.split_whitespace().next())
        .ok_or("missing compiler version")?
        .to_owned();
    let config_file = lib.join("multirust-config.toml");
    let mut config: toml::Value = toml::from_str(&fs::read_to_string(&config_file)?)?;
    let installed = config
        .get_mut("components")
        .and_then(|v| v.as_array_mut())
        .ok_or("missing installed components")?;
    installed.sort_by_cached_key(|v| v.to_string());
    let mut components = BTreeSet::new();
    let mut targets = BTreeSet::new();
    for c in installed {
        let pkg = c["pkg"].as_str().ok_or("missing component name")?;
        if pkg == "rust-std" {
            targets.insert(
                c["target"]
                    .as_str()
                    .ok_or("missing Rust target")?
                    .to_owned(),
            );
        } else {
            components.insert(pkg.strip_suffix("-preview").unwrap_or(pkg).to_owned());
        }
    }
    if req.action == "remove"
        && (!req.components.is_disjoint(&components) || !req.targets.is_disjoint(&targets))
    {
        return Err("cannot remove a required toolchain component or host target".into());
    }
    fs::write(config_file, toml::to_string(&config)?)?;
    let list = fs::read_to_string(lib.join("components"))?;
    let mut lines: Vec<_> = list.lines().collect();
    lines.sort_unstable();
    fs::write(lib.join("components"), format!("{}\n", lines.join("\n")))?;
    let notice = format!(
        "Official Rust distribution, {date}, {host}, {profile} profile. Components: {}. Targets: {}.",
        components.iter().cloned().collect::<Vec<_>>().join(", "),
        targets.iter().cloned().collect::<Vec<_>>().join(", ")
    );
    let record = Record {
        profile: profile.into(),
        date,
        version: version.clone(),
        components,
        targets,
    };
    fs::write(tree.join(rustup::RECORD), serde_json::to_vec(&record)?)?;
    let mut prepared = manifest_with_limit(&tree, "{}", 100_000)?;
    let digest = hash(&serde_json::to_vec(&prepared.entries)?);
    prepared.identity = serde_json::to_string(&Identity {
        recipe: "rust-toolchain-v1".into(),
        name: name.clone(),
        version,
        bottle_url: "https://static.rust-lang.org/dist".into(),
        bottle_tag: "rustup".into(),
        bottle_digest: digest.clone(),
        version_scheme: None, metadata_digest: hash(metadata.as_bytes()),
        preparation_digest: Some(digest),
        dependencies: vec![],
        preparation_notices: vec![notice],
        formula_review: None, service: None, tap_metadata: None, tap_conflicts: vec![], cask_binaries: None,
        postgresql_links: None,
        keg_only: true,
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
        serde_json::to_vec(
            &serde_json::json!({"format":1,"requested":names,"generations":{name:generation}}),
        )?,
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[ignore = "downloads an official release using the supplied staged Rust manager"]
    fn prepare_official_distribution() -> Result<()> {
        let manager = std::env::var_os("IRNBRU_TEST_RUSTUP").ok_or("missing test manager")?;
        let output =
            std::env::var_os("IRNBRU_PREPARED_TEST_ROOT").ok_or("missing test workspace")?;
        let output = Path::new(&output);
        let req: Request = serde_json::from_str(&std::env::var("IRNBRU_TEST_RUST_REQUEST")?)?;
        let names = [format!("rustup.{}", req.channel)];
        let active = std::env::var_os("IRNBRU_TEST_RUST_PREVIOUS")
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|| output.with_file_name("not-installed"));
        prepare_using(req, &names, output, Path::new(&manager), &active)
    }
}
