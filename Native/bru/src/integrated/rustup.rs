//! Selection is per user. Only the daemon publishes a toolchain or changes a channel.
use super::request;
use crate::{
    Result,
    rustup::{self, Record, Request},
};
use std::{
    collections::BTreeSet,
    env,
    ffi::OsString,
    fs,
    io::ErrorKind,
    os::unix::{fs::symlink, process::CommandExt},
    path::{Path, PathBuf},
    process::Command,
};

fn installed() -> Result<Vec<String>> {
    installed_in(Path::new("/opt/bru/opt"))
}

fn installed_in(opt: &Path) -> Result<Vec<String>> {
    let mut channels = Vec::new();
    for entry in fs::read_dir(opt)? {
        let entry = entry?;
        let name = entry.file_name();
        if let Some(channel) = name.to_str().and_then(|n| n.strip_prefix("rustup."))
            && entry.path().try_exists()?
        {
            channels.push(rustup::channel(channel)?);
        }
    }
    channels.sort();
    Ok(channels)
}

fn settings_home() -> Result<PathBuf> {
    Ok(PathBuf::from(env::var_os("HOME").ok_or("HOME is missing")?)
        .join(".local/share/irnbru/rustup"))
}

fn set_default(channel: &str, only_if_unset: bool) -> Result<()> {
    installed_tree(channel)?;
    let mut cmd = manager()?;
    // Serialize an automatic first selection with other installs and explicit default changes.
    let home = fs::File::open(settings_home()?)?;
    home.lock()?;
    cmd.arg("default");
    if only_if_unset {
        let result = cmd.output()?;
        if result.status.success() {
            return Ok(());
        }
        let error = String::from_utf8_lossy(&result.stderr);
        if error.trim() != "error: no default toolchain is configured" {
            return Err(error.trim().to_owned().into());
        }
    }
    if !cmd.arg(channel).status()?.success() {
        return Err("could not select the default Rust toolchain".into());
    }
    Ok(())
}

// Give upstream selection its own settings/overrides and a view of approved toolchains.
// The selected name is resolved again against the protected store before executing a tool.
fn manager() -> Result<Command> {
    let home = settings_home()?;
    let view = home.join("toolchains");
    sync_toolchain_view(&view, Path::new("/opt/bru/opt"))?;
    let mut cmd = Command::new(rustup::MANAGER);
    cmd.env("RUSTUP_HOME", home)
        .env("RUSTUP_AUTO_INSTALL", "0")
        .env_remove("RUSTUP_OVERRIDE_UNIX_FALLBACK_SETTINGS");
    Ok(cmd)
}

fn sync_toolchain_view(view: &Path, opt: &Path) -> Result<()> {
    fs::create_dir_all(view)?;
    // Only remove the exact links we publish. Rustup settings and foreign entries are user-owned.
    for entry in fs::read_dir(view)? {
        let entry = entry?;
        let name = entry.file_name();
        let Some(channel) = name
            .to_str()
            .and_then(|name| name.strip_suffix(&format!("-{}", rustup::host())))
            .and_then(|channel| rustup::channel(channel).ok())
        else {
            continue;
        };
        let target = opt.join(format!("rustup.{channel}"));
        if fs::read_link(entry.path()).is_ok_and(|path| path == target) && !target.try_exists()? {
            match fs::remove_file(entry.path()) {
                Ok(()) => (),
                Err(error) if error.kind() == ErrorKind::NotFound => (),
                Err(error) => return Err(error.into()),
            }
        }
    }
    for channel in installed_in(opt)? {
        let link = view.join(format!("{channel}-{}", rustup::host()));
        let target = opt.join(format!("rustup.{channel}"));
        match symlink(&target, &link) {
            Ok(()) => (),
            Err(e) if e.kind() == ErrorKind::AlreadyExists && fs::read_link(link)? == target => (),
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

fn configured_default() -> Option<String> {
    // Directory and environment overrides do not change rustup's configured default.
    let output = manager().ok()?.arg("default").output().ok()?;
    if !output.status.success() {
        return None;
    }
    let name = std::str::from_utf8(&output.stdout)
        .ok()?
        .split_whitespace()
        .next()?;
    rustup::channel(name).ok()
}

fn selection() -> Result<(String, Option<PathBuf>)> {
    let output = manager()?.args(["show", "active-toolchain"]).output()?;
    if !output.status.success() {
        let message = String::from_utf8_lossy(&output.stderr);
        let message = message.trim();
        if message.ends_with("the default toolchain does not describe an installed toolchain") {
            return Err(format!(
                "{message}\nRun rustup toolchain list and rustup default <toolchain> to choose an installed default."
            ).into());
        }
        return Err(message.to_owned().into());
    }
    let text = std::str::from_utf8(&output.stdout)?;
    let channel = rustup::channel(
        text.split_whitespace()
            .next()
            .ok_or("use rustup default TOOLCHAIN to select an installed toolchain")?,
    )?;
    let project = text
        .trim()
        .split_once(" (overridden by '")
        .and_then(|(_, path)| path.strip_suffix("')"))
        .map(PathBuf::from)
        .filter(|path| path.is_file());
    Ok((channel, project))
}

fn selected() -> Result<String> {
    Ok(selection()?.0)
}

fn installed_tree(channel: &str) -> Result<PathBuf> {
    let tree = rustup::root(channel)
        .canonicalize()
        .map_err(|_| format!("run rustup toolchain install {channel}"))?;
    let parent = Path::new("/opt/bru/pkg").join(format!("rustup.{channel}"));
    if tree.parent() != Some(&parent) {
        return Err("unexpected Rust toolchain location".into());
    }
    Ok(tree)
}

fn check_requirements(path: &Path, tree: &Path, channel: &str) -> Result<()> {
    let data = fs::read_to_string(path)?;
    if path.ends_with("rust-toolchain") && rustup::channel(data.trim()).is_ok() {
        return Ok(());
    }
    let doc: toml::Value = toml::from_str(&data)?;
    let config = doc
        .get("toolchain")
        .ok_or("missing toolchain declaration")?;
    let record = Record::read(tree)?;
    for (key, command, have) in [
        ("components", "component", &record.components),
        ("targets", "target", &record.targets),
    ] {
        if let Some(list) = config.get(key) {
            for item in list.as_array().ok_or("invalid toolchain requirements")? {
                let item = item.as_str().ok_or("invalid toolchain requirement")?;
                if !have.contains(item) {
                    return Err(
                        format!("run rustup {command} add {item} --toolchain {channel}").into(),
                    );
                }
            }
        }
    }
    Ok(())
}

fn execute(tool: &str, explicit: Option<String>, args: Vec<OsString>) -> Result<()> {
    let (channel, project) = match explicit {
        Some(value) => (value, None),
        None => selection()?,
    };
    let tree = installed_tree(&channel)?;
    if let Some(path) = project {
        check_requirements(&path, &tree, &channel)?;
    }
    let bin = tree.join("bin");
    let program = bin.join(tool);
    if !program.is_file() {
        return Err(format!(
            "{tool} is unavailable in {channel}; check rustup component list --installed"
        )
        .into());
    }
    if tool == "cargo" && super::cargo::dispatch(&channel, &args)? {
        return Ok(());
    }
    let path = env::join_paths(
        std::iter::once(bin).chain(env::split_paths(&env::var_os("PATH").unwrap_or_default())),
    )?;
    Err(Command::new(program)
        .args(args)
        .env("PATH", path)
        .env("RUSTUP_TOOLCHAIN", channel)
        .exec()
        .into())
}

fn change(action: &str, args: &[String], kind: Option<&str>) -> Result<()> {
    for key in [
        "RUSTUP_DIST_SERVER",
        "RUSTUP_DIST_ROOT",
        "RUSTUP_UPDATE_ROOT",
    ] {
        if env::var_os(key).is_some() {
            return Err("protected toolchains require the official Rust distribution".into());
        }
    }
    let mut it = args.iter();
    let mut channels = Vec::new();
    let mut req = Request {
        channel: String::new(),
        action: action.into(),
        profile: None,
        components: BTreeSet::new(),
        targets: BTreeSet::new(),
    };
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--profile" if kind.is_none() => {
                req.profile = Some(it.next().ok_or("missing profile")?.clone())
            }
            "--component" | "-c" if kind.is_none() => {
                req.components
                    .insert(it.next().ok_or("missing component")?.clone());
            }
            "--target" | "-t" if kind.is_none() => {
                req.targets
                    .insert(it.next().ok_or("missing target")?.clone());
            }
            "--toolchain" if kind.is_some() => {
                channels.push(rustup::channel(it.next().ok_or("missing toolchain")?)?)
            }
            s if s.starts_with('-') => return Err(format!("unsupported rustup option {s}").into()),
            s => match kind {
                Some("component") => {
                    req.components.insert(s.into());
                }
                Some("target") => {
                    req.targets.insert(s.into());
                }
                _ => channels.push(rustup::channel(s)?),
            },
        }
    }
    if kind.is_some() && req.components.is_empty() && req.targets.is_empty() {
        return Err("specify an item to change".into());
    }
    if channels.is_empty() {
        if action == "update" {
            channels = installed()?;
        } else if kind.is_some() {
            channels.push(selected()?);
        } else {
            return Err("specify a toolchain to install or uninstall".into());
        }
    }
    let select_default = action == "install" || (action == "update" && !args.is_empty());
    if action == "uninstall" && configured_default().is_some_and(|name| channels.contains(&name)) {
        eprintln!(
            "warning: removing the default Rust toolchain; use rustup default <toolchain> to choose another"
        );
    }
    for channel in channels {
        req.channel = channel;
        let (operation, subject) = if action == "uninstall" {
            ("uninstall", format!("rustup.{}", req.channel))
        } else {
            (
                "bottle-install",
                format!("rustup:{}", serde_json::to_string(&req)?),
            )
        };
        let reply = request(operation, &subject)?;
        println!(
            "{}",
            reply["result"]
                .as_str()
                .ok_or("invalid toolchain response")?
        );
        if select_default {
            set_default(&req.channel, true)?;
        } else if action == "uninstall"
            && let Err(error) = manager()
        {
            eprintln!("warning: could not refresh the local Rust toolchain list: {error}");
        }
    }
    Ok(())
}

pub fn run(tool: &str, mut argv: Vec<OsString>) -> Result<()> {
    if tool != "rustup" {
        let explicit = argv
            .first()
            .and_then(|v| v.to_str())
            .and_then(|s| s.strip_prefix('+'))
            .map(rustup::channel)
            .transpose()?;
        if explicit.is_some() {
            argv.remove(0);
        }
        return execute(tool, explicit, argv);
    }
    let args = argv
        .iter()
        .map(|v| {
            v.to_str()
                .ok_or("rustup arguments must be UTF-8")
                .map(str::to_owned)
        })
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let words: Vec<_> = args.iter().map(String::as_str).collect();
    match words.as_slice() {
        ["toolchain", "install" | "add", ..] => change("install", &args[2..], None),
        ["toolchain", "uninstall" | "remove", ..] => change("uninstall", &args[2..], None),
        ["update", ..] => change("update", &args[1..], None),
        [
            kind @ ("component" | "target"),
            action @ ("add" | "remove"),
            ..,
        ] => change(action, &args[2..], Some(kind)),
        ["toolchain", "list"] => {
            for name in installed()? {
                println!("{name}-{}", rustup::host());
            }
            Ok(())
        }
        ["default", value] => set_default(&rustup::channel(value)?, false),
        ["override", "set", value] => {
            installed_tree(&rustup::channel(value)?)?;
            Err(manager()?.args(argv).exec().into())
        }
        []
        | ["default"]
        | ["override", "list" | "unset"]
        | ["show"]
        | ["show", "active-toolchain"]
        | ["--version" | "-V" | "--help" | "-h"]
        | ["component" | "target", "list"]
        | ["component" | "target", "list", "--installed"] => {
            Err(manager()?.args(argv).exec().into())
        }
        ["which", command] if rustup::PROXIES.contains(command) => {
            let path = installed_tree(&selected()?)?.join("bin").join(command);
            if !path.is_file() {
                return Err("tool is missing from the selected toolchain".into());
            }
            println!("{}", path.display());
            Ok(())
        }
        ["run", name, command, ..] if rustup::PROXIES.contains(command) && *command != "rustup" => {
            execute(command, Some(rustup::channel(name)?), argv[3..].to_vec())
        }
        ["self", ..] => {
            Err("manage rustup itself with bru upgrade rustup or bru uninstall rustup".into())
        }
        _ => Err("unsupported protected rustup operation".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn view_drops_removed_channels_without_touching_other_entries() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let opt = dir.path().join("opt");
        let view = dir.path().join("toolchains");
        fs::create_dir(&opt)?;
        let pinned = opt.join("rustup.1.100.1");
        let floating = opt.join("rustup.1.100");
        fs::create_dir(&pinned)?;
        fs::create_dir(&floating)?;
        sync_toolchain_view(&view, &opt)?;

        let pinned_link = view.join(format!("1.100.1-{}", rustup::host()));
        let floating_link = view.join(format!("1.100-{}", rustup::host()));
        let foreign = view.join(format!("stable-{}", rustup::host()));
        let custom = view.join(format!("beta-{}", rustup::host()));
        symlink(dir.path().join("elsewhere"), &foreign)?;
        fs::create_dir(&custom)?;
        assert_eq!(fs::read_link(&pinned_link)?, pinned);
        fs::remove_dir(&pinned)?;

        sync_toolchain_view(&view, &opt)?;
        assert_eq!(
            fs::read_link(&pinned_link).unwrap_err().kind(),
            ErrorKind::NotFound
        );
        assert_eq!(fs::read_link(&floating_link)?, floating);
        assert_eq!(fs::read_link(&foreign)?, dir.path().join("elsewhere"));
        assert!(custom.is_dir());

        fs::create_dir(&pinned)?;
        sync_toolchain_view(&view, &opt)?;
        assert_eq!(fs::read_link(&pinned_link)?, pinned);
        Ok(())
    }

    #[test]
    fn project_requires_approved_components_and_targets() -> Result<()> {
        let job = tempfile::tempdir()?;
        let tree = job.path().join("generation");
        let record = tree.join(rustup::RECORD);
        fs::create_dir_all(record.parent().unwrap())?;
        fs::write(
            record,
            r#"{"profile":"minimal","date":"2026-11-27","version":"1.100.1","components":["cargo","rustc"],"targets":["aarch64-apple-darwin"]}"#,
        )?;
        let file = job.path().join("rust-toolchain.toml");
        for (key, item, command) in [
            ("components", "clippy", "component"),
            ("targets", "wasm32-unknown-unknown", "target"),
        ] {
            fs::write(
                &file,
                format!("[toolchain]\nchannel='stable'\n{key}=['{item}']"),
            )?;
            assert_eq!(
                check_requirements(&file, &tree, "stable")
                    .unwrap_err()
                    .to_string(),
                format!("run rustup {command} add {item} --toolchain stable")
            );
        }
        fs::write(&file, "[toolchain]\nchannel='stable'\ncomponents=['rustc']")?;
        check_requirements(&file, &tree, "stable")
    }

    #[test]
    fn accepts_only_official_native_toolchain_names() {
        for name in ["stable", "beta", "nightly-2026-11-01", "1.100", "1.100.1"] {
            assert_eq!(
                rustup::channel(&format!("{name}-{}", rustup::host())).unwrap(),
                name
            );
        }
        for name in [
            "local",
            "../stable",
            "nightly-x86_64-unknown-linux-gnu",
            "--help",
            "https://example.com",
        ] {
            assert!(rustup::channel(name).is_err());
        }
    }
}
