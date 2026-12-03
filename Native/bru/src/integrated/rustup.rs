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
    os::unix::{fs::symlink, process::CommandExt},
    path::{Path, PathBuf},
    process::Command,
};

fn installed() -> Result<Vec<String>> {
    let mut channels = Vec::new();
    for entry in fs::read_dir("/opt/bru/opt")? {
        let name = entry?.file_name();
        if let Some(channel) = name.to_str().and_then(|n| n.strip_prefix("rustup.")) {
            channels.push(rustup::channel(channel)?);
        }
    }
    channels.sort();
    Ok(channels)
}

// Give upstream selection its own settings/overrides and a view of approved toolchains.
// The selected name is resolved again against the protected store before executing a tool.
fn manager() -> Result<Command> {
    let home = PathBuf::from(env::var_os("HOME").ok_or("HOME is missing")?)
        .join(".local/share/irnbru/rustup");
    let view = home.join("toolchains");
    fs::create_dir_all(&view)?;
    for channel in installed()? {
        let link = view.join(format!("{channel}-{}", rustup::host()));
        let target = rustup::root(&channel);
        match symlink(&target, &link) {
            Ok(()) => (),
            Err(e)
                if e.kind() == std::io::ErrorKind::AlreadyExists
                    && fs::read_link(link)? == target =>
            {
                ()
            }
            Err(e) => return Err(e.into()),
        }
    }
    let mut cmd = Command::new(rustup::MANAGER);
    cmd.env("RUSTUP_HOME", home)
        .env("RUSTUP_AUTO_INSTALL", "0")
        .env_remove("RUSTUP_OVERRIDE_UNIX_FALLBACK_SETTINGS");
    Ok(cmd)
}

fn selected() -> Result<String> {
    let output = manager()?.args(["show", "active-toolchain"]).output()?;
    if !output.status.success() {
        return Err(String::from_utf8_lossy(&output.stderr)
            .trim()
            .to_owned()
            .into());
    }
    let text = std::str::from_utf8(&output.stdout)?;
    rustup::channel(
        text.split_whitespace()
            .next()
            .ok_or("use rustup default TOOLCHAIN to select an installed toolchain")?,
    )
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

fn execute(tool: &str, explicit: Option<String>, args: Vec<OsString>) -> Result<()> {
    let channel = match explicit {
        Some(value) => value,
        None => selected()?,
    };
    let tree = installed_tree(&channel)?;
    // Upstream reports the winning override. Only a winning toolchain file adds requirements.
    if env::var_os("RUSTUP_TOOLCHAIN").is_none() {
        let output = manager()?.args(["show", "active-toolchain"]).output()?;
        let description = std::str::from_utf8(&output.stdout)?.trim();
        if let Some((name, source)) = description.split_once(" (overridden by '") {
            if rustup::channel(name)? == channel {
                if let Some(path) = source
                    .strip_suffix("')")
                    .map(Path::new)
                    .filter(|p| p.is_file())
                {
                    let data = fs::read_to_string(path)?;
                    if let Ok(doc) = toml::from_str::<toml::Value>(&data) {
                        let record = Record::read(&tree)?;
                        for (key, command, have) in [
                            ("components", "component", &record.components),
                            ("targets", "target", &record.targets),
                        ] {
                            if let Some(list) = doc
                                .get("toolchain")
                                .and_then(|v| v.get(key))
                                .and_then(|v| v.as_array())
                            {
                                for value in list {
                                    let item = value
                                        .as_str()
                                        .ok_or("invalid project toolchain requirement")?;
                                    if !have.contains(item) {
                                        return Err(format!(
                                            "run rustup {command} add {item} --toolchain {channel}"
                                        )
                                        .into());
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    let bin = tree.join("bin");
    let program = bin.join(tool);
    if !program.is_file() {
        return Err(format!(
            "{tool} is unavailable in {channel}; check rustup component list --installed"
        )
        .into());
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
        ["default", value] | ["override", "set", value] => {
            installed_tree(&rustup::channel(value)?)?;
            Err(manager()?.args(argv).exec().into())
        }
        ["default"]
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
