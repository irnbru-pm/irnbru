use crate::{
    Result,
    cargo_tool::{Request, crate_name, version},
};
use std::{
    env,
    ffi::OsString,
    fs,
    io::ErrorKind,
    path::{Path, PathBuf},
};

fn install_request(channel: &str, args: &[OsString]) -> Option<Request> {
    let binstall = match args.first()?.to_str()? {
        "install" => false,
        "binstall" => true,
        _ => return None,
    };
    let mut args = args[1..].iter();
    let mut name = None;
    let mut requested_version = None;
    let mut locked = false;
    let mut signed = false;
    while let Some(arg) = args.next() {
        match arg.to_str()? {
            "--locked" if !binstall => locked = true,
            "--only-signed" if binstall => signed = true,
            "-y" | "--no-confirm" if binstall => (),
            "--version" if requested_version.is_none() => {
                requested_version = Some(args.next()?.to_str()?)
            }
            option if requested_version.is_none() && option.starts_with("--version=") => {
                requested_version = option.strip_prefix("--version=");
            }
            spec if name.is_none() => {
                let (krate, selector) = spec
                    .split_once('@')
                    .map_or((spec, None), |(n, v)| (n, Some(v)));
                if !crate_name(krate) || (selector.is_some() && requested_version.is_some()) {
                    return None;
                }
                name = Some(krate);
                requested_version = selector.or(requested_version);
            }
            _ => return None,
        }
    }
    if requested_version.is_some_and(|v| !version(v)) {
        return None;
    }
    Some(Request {
        channel: channel.into(),
        name: name?.into(),
        version: requested_version.map(str::to_owned),
        binstall,
        fallback: false,
        locked,
        signed,
    })
}

fn custom_config(base: &Path, binstall: bool) -> bool {
    // Cargo will read either spelling. If parsing fails, let Cargo report it.
    for file in ["config", "config.toml"] {
        let text = match fs::read_to_string(base.join(file)) {
            Ok(text) => text,
            Err(error) if error.kind() == ErrorKind::NotFound => continue,
            Err(_) => return true,
        };
        let Ok(config) = text.parse::<toml::Table>() else {
            return true;
        };
        if binstall
            && config
                .get("alias")
                .and_then(|aliases| aliases.get("binstall"))
                .is_some()
        {
            return true;
        }
        if config.keys().any(|key| {
            matches!(
                key.as_str(),
                "include"
                    | "install"
                    | "registries"
                    | "registry"
                    | "source"
                    | "net"
                    | "build"
                    | "target"
                    | "http"
            )
        }) {
            return true;
        }
    }
    false
}

fn custom_install_environment(binstall: bool) -> bool {
    if env::vars_os().any(|(key, _)| {
        key.to_str().is_some_and(|key| {
            matches!(
                key,
                "CARGO_HOME"
                    | "CARGO_INSTALL_ROOT"
                    | "RUSTC"
                    | "RUSTC_WRAPPER"
                    | "RUSTC_WORKSPACE_WRAPPER"
                    | "RUSTFLAGS"
                    | "CARGO_ENCODED_RUSTFLAGS"
            ) || [
                "CARGO_REGISTRY_",
                "CARGO_REGISTRIES_",
                "CARGO_SOURCE_",
                "CARGO_BUILD_",
                "CARGO_TARGET_",
                "CARGO_NET_",
                "CARGO_HTTP_",
            ]
            .iter()
            .any(|prefix| key.starts_with(prefix))
                || (binstall && (key.starts_with("BINSTALL_") || key == "CARGO_ALIAS_BINSTALL"))
        })
    }) {
        return true;
    }
    let Some(home) = env::var_os("HOME").map(PathBuf::from) else {
        return true;
    };
    let cargo_home = home.join(".cargo");
    if custom_config(&cargo_home, binstall)
        || (binstall && cargo_home.join("binstall.toml").is_file())
    {
        return true;
    }
    binstall
        && env::current_dir().is_ok_and(|cwd| {
            cwd.ancestors()
                .any(|dir| custom_config(&dir.join(".cargo"), binstall))
        })
}

unsafe extern "C" {
    fn bru_prefer_cargo_binstall() -> bool;
}

fn select_install_mode(
    req: &mut Request,
    prefer_binary: bool,
    available: impl FnOnce(&Request) -> bool,
) {
    if !req.binstall && !req.locked && prefer_binary && available(req) {
        req.binstall = true;
        req.fallback = true;
    }
}

pub(super) fn dispatch(channel: &str, args: &[OsString]) -> Result<bool> {
    let Some(mut req) =
        install_request(channel, args).filter(|req| !custom_install_environment(req.binstall))
    else {
        return Ok(false);
    };
    select_install_mode(&mut req, unsafe { bru_prefer_cargo_binstall() }, |req| {
        use std::os::unix::fs::PermissionsExt;
        req.binstall_binary().is_ok_and(|path| {
            path.metadata()
                .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        }) && !custom_install_environment(true)
    });
    let reply = super::request(
        "bottle-install",
        &format!("cargo:{}", serde_json::to_string(&req)?),
    )?;
    outln!(
        "{}",
        reply["result"]
            .as_str()
            .ok_or("invalid Cargo installation reply")?
    );
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefers_installed_binstall_only_for_compatible_source_requests() {
        for (prefer, available, expected) in [
            (true, true, true),
            (true, false, false),
            (false, true, false),
            (false, false, false),
        ] {
            let mut req =
                install_request("stable", &["install".into(), "hyperfine@2.0.0".into()]).unwrap();
            select_install_mode(&mut req, prefer, |_| available);
            assert_eq!(req.binstall, expected);
            assert_eq!(req.fallback, expected);
            assert_eq!(req.version.as_deref(), Some("2.0.0"));
            req.validate().unwrap();
        }
        let mut locked = install_request(
            "stable",
            &["install".into(), "--locked".into(), "hyperfine".into()],
        )
        .unwrap();
        select_install_mode(&mut locked, true, |_| true);
        assert!(!locked.binstall);
        let mut explicit = install_request(
            "stable",
            &[
                "binstall".into(),
                "--only-signed".into(),
                "hyperfine".into(),
            ],
        )
        .unwrap();
        select_install_mode(&mut explicit, false, |_| false);
        assert!(explicit.binstall && explicit.signed && !explicit.fallback);
        let mut binary =
            install_request("stable", &["binstall".into(), "hyperfine".into()]).unwrap();
        select_install_mode(&mut binary, true, |_| true);
        assert!(binary.binstall && !binary.fallback);
    }

    #[test]
    fn intercepts_registry_installs_and_preserves_overrides() {
        let request = |words: &[&str]| {
            install_request(
                "stable",
                &words.iter().map(OsString::from).collect::<Vec<_>>(),
            )
        };
        let source = request(&["install", "--locked", "ripgrep@14.1.1"]).unwrap();
        assert!(source.locked && !source.binstall);
        assert_eq!(source.version.as_deref(), Some("14.1.1"));
        let binary = request(&["binstall", "ripgrep", "--only-signed", "-y"]).unwrap();
        assert!(binary.signed && binary.binstall);
        let exact = request(&["install", "--version=14.1.1", "ripgrep"]).unwrap();
        assert_eq!(exact.version.as_deref(), Some("14.1.1"));
        for args in [
            &["install", "--path", "."][..],
            &["install", "ripgrep", "--root", "/tmp/tools"],
            &["binstall", "--install-path", "/tmp/tools", "ripgrep"],
            &["install", "--list"],
            &["binstall", "--dry-run", "ripgrep"],
            &["build"],
        ] {
            assert!(request(args).is_none(), "{args:?}");
        }
    }
}
