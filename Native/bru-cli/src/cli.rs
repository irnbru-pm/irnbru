use std::ffi::{OsStr, OsString};
use std::path::Path;

// New commands must be chosen carefully to preserve established abbreviations.
const COMMANDS: &[&str] = &[
    "install", "uninstall", "cleanup", "upgrade", "list", "outdated", "doctor", "tap",
    #[cfg(debug_assertions)]
    "plan",
];

fn expand(argument: &mut OsString, commands: &[&str]) -> Result<(), String> {
    match argument.to_str() {
        Some("ls") => *argument = "list".into(),
        Some("od") => *argument = "outdated".into(),
        Some("rm") => *argument = "uninstall".into(),
        _ => {}
    }
    let Some(prefix) = argument.to_str() else {
        return Err("command must be UTF-8".into());
    };
    if commands.contains(&prefix) || prefix.starts_with('-') {
        return Ok(());
    }
    let matches: Vec<_> = commands
        .iter()
        .filter(|command| !prefix.is_empty() && command.starts_with(prefix))
        .collect();
    match matches.as_slice() {
        [command] => {
            *argument = OsString::from(**command);
            Ok(())
        }
        [] => Err(format!("unknown command {prefix:?}; use bru --help")),
        _ => Err(format!(
            "ambiguous command {prefix:?}: {}; use a longer abbreviation",
            matches
                .iter()
                .map(|command| **command)
                .collect::<Vec<_>>()
                .join(", ")
        )),
    }
}

/// Use argv[0], not current_exe(): resolving a symlink would lose the invocation name.
pub fn normalize(program: &OsStr, mut args: Vec<OsString>) -> Result<Vec<OsString>, String> {
    if Path::new(program)
        .file_name()
        .is_some_and(|s| s == "brx" || s == "brux")
    {
        return Err("execution aliases are unsupported; use bru --help".into());
    }
    // macOS passes the entire shebang suffix as one argument.
    if args.first().and_then(|arg| arg.to_str()).is_some_and(|arg| arg.starts_with("run ")) {
        let words = args.remove(0);
        args.splice(0..0, words.to_str().unwrap().split_whitespace().map(OsString::from));
    }
    if let Some(first) = args.first_mut() {
        // Script verbs are exact-only so existing package abbreviations (notably un) survive.
        if !matches!(first.to_str(), Some("bless" | "run" | "unbless" | "secret" | "services")) {
            expand(first, COMMANDS)?;
        }
    }
    Ok(args)
}

/// Compatibility is opt-in; a shell alias must pass --brew because it changes argv[0].
pub fn invocation(
    program: &OsStr,
    mut args: Vec<OsString>,
) -> Result<(bool, Vec<OsString>), String> {
    let brew = Path::new(program).file_name().is_some_and(|s| s == "brew")
        || args.first().is_some_and(|s| s == "--brew");
    if args.first().is_some_and(|s| s == "--brew") {
        args.remove(0);
    }
    let mut args = normalize(program, args)?;
    if !brew {
        return Ok((false, args));
    }
    let Some(command) = args.first().and_then(|s| s.to_str()) else {
        return Ok((true, args));
    };
    if command == "services" { return Ok((true, args)); }
    if !matches!(
        command,
        "install"
            | "uninstall"
            | "cleanup"
            | "upgrade"
            | "list"
            | "outdated"
            | "--help"
            | "-h"
            | "--version"
            | "-v"
            | "--prefix"
    ) {
        return Err(format!(
            "brew compatibility: unsupported command {command:?}; use bru --brew --help"
        ));
    }
    let command = command.to_owned();
    let mut translated = vec![args.remove(0)];
    let mut positional = false;
    for arg in args {
        let value = arg
            .to_str()
            .ok_or("brew compatibility arguments must be UTF-8")?;
        if value == "--" && !positional {
            positional = true;
            continue;
        }
        if !positional
            && value == "--formula"
            && matches!(
                command.as_str(),
                "install" | "uninstall" | "upgrade" | "list"
            )
        {
            continue;
        }
        if !positional && matches!((command.as_str(), value), ("upgrade", "--allow-running") | ("outdated", "--refresh")) {
            translated.push(arg);
            continue;
        }
        if value.starts_with('-') {
            return Err(format!("brew compatibility: unsupported option {value:?}"));
        }
        let value = value.strip_prefix("homebrew/core/").unwrap_or(value);
        if value.contains('/') || bru_types::qualified(value).is_some() {
            return Err("taps, casks, URLs and local formulae are unsupported; only Homebrew core bottles are supported".into());
        }
        translated.push(value.into());
    }
    if command == "list" && translated.len() == 1 {
        translated.push("--all".into());
    }
    Ok((true, translated))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cleanup_preserves_scope_and_rejects_running_override() {
        for args in [vec!["cleanup"], vec!["cleanup", "jq", "tree"]] {
            let values: Vec<OsString> = args.into_iter().map(Into::into).collect();
            assert_eq!(invocation(OsStr::new("bru"), values.clone()).unwrap().1, values);
        }
        assert!(invocation(OsStr::new("brew"), vec!["cleanup".into(), "--allow-running".into()]).is_err());
        assert!(invocation(OsStr::new("brew"), vec!["cleanup".into(), "--formula".into()]).is_err());
    }

    #[test]
    fn script_commands_preserve_arguments_without_changing_package_shortcuts() {
        for command in ["bless", "run", "unbless"] {
            let args: Vec<OsString> = [command, "script with spaces.sh", "two words", "$(false)"].map(Into::into).into();
            assert_eq!(invocation(OsStr::new("bru"), args.clone()).unwrap().1, args);
            assert!(invocation(OsStr::new("brew"), args).is_err());
        }
        assert_eq!(normalize(OsStr::new("bru"), vec!["run -- /bin/sh".into(), "script.sh".into()]).unwrap(),
            ["run", "--", "/bin/sh", "script.sh"].map(OsString::from));
        assert_eq!(normalize(OsStr::new("bru"), vec!["un".into(), "jq".into()]).unwrap(),
            ["uninstall", "jq"].map(OsString::from));
        for abbreviation in ["b", "r", "unb"] {
            assert!(normalize(OsStr::new("bru"), vec![abbreviation.into()]).is_err());
        }
    }

    #[test]
    fn npm_launcher_can_dispatch_protected_operations() {
        for action in ["install", "uninstall"] {
            let args = ["--npm", action, "@scope/tool"].map(OsString::from).to_vec();
            assert_eq!(invocation(OsStr::new("bru"), args.clone()).unwrap().1, args);
            assert!(invocation(OsStr::new("brew"), args).is_err());
        }
    }

    #[test]
    fn supported_shortcuts_preserve_arguments() {
        for program in ["bru", "brew"] {
            assert_eq!(
                invocation(OsStr::new(program), vec!["od".into(), "--refresh".into()]).unwrap().1,
                ["outdated", "--refresh"].map(OsString::from)
            );
            for (alias, command) in [
                ("i", "install"),
                ("un", "uninstall"),
                ("rm", "uninstall"),
                ("out", "outdated"),
                ("od", "outdated"),
                ("up", "upgrade"),
                ("l", "list"),
                ("ls", "list"),
            ] {
                assert_eq!(
                    invocation(OsStr::new(program), vec![alias.into(), "jq".into()])
                        .unwrap()
                        .1,
                    [command, "jq"].map(OsString::from)
                );
            }
        }
        for command in ["p", "plan"] {
            let result = normalize(OsStr::new("bru"), vec![command.into(), "jq".into()]);
            if cfg!(debug_assertions) {
                assert_eq!(result.unwrap(), ["plan", "jq"].map(OsString::from));
            } else {
                assert!(result.unwrap_err().contains("unknown command"));
            }
        }
        assert_eq!(
            invocation(OsStr::new("bru"), vec!["--brew".into(), "ls".into()])
                .unwrap()
                .1,
            ["list", "--all"].map(OsString::from)
        );
    }

    #[test]
    fn every_unique_prefix_resolves_without_changing_arguments() {
        for command in COMMANDS {
            for length in 1..=command.len() {
                let prefix = &command[..length];
                let result = normalize(OsStr::new("bru"), vec![prefix.into(), "jq".into()]);
                if COMMANDS
                    .iter()
                    .filter(|other| other.starts_with(prefix))
                    .count()
                    == 1
                {
                    assert_eq!(result.unwrap(), [*command, "jq"].map(OsString::from));
                } else {
                    assert!(result.unwrap_err().contains("ambiguous"));
                }
            }
        }
    }

    #[test]
    fn compatibility_rejects_unsupported_options_and_sources() {
        for args in [
            vec!["install", "--reinstall", "jq"],
            vec!["install", "--cask", "jq"],
            vec!["install", "owner/tap/jq"],
            vec!["install", "formula.owner.tap.jq"],
            vec!["plan", "jq"],
            vec!["install", "--ignore-dependencies", "jq"],
        ] {
            assert!(
                invocation(
                    OsStr::new("brew"),
                    args.into_iter().map(OsString::from).collect()
                )
                .is_err()
            );
        }
        assert_eq!(
            invocation(
                OsStr::new("brew"),
                ["i", "--formula", "homebrew/core/jq"]
                    .map(OsString::from)
                    .to_vec()
            )
            .unwrap()
            .1,
            ["install", "jq"].map(OsString::from)
        );
    }

    #[test]
    fn unsupported_commands_and_execution_aliases_are_rejected() {
        for command in [
            "exec",
            "e",
            "s",
            "status",
            "reinstall",
        ] {
            assert!(normalize(OsStr::new("bru"), vec![command.into()]).is_err());
        }
        assert!(
            normalize(OsStr::new("bru"), vec!["u".into()])
                .unwrap_err()
                .contains("ambiguous")
        );
        for program in ["brx", "brux"] {
            assert!(invocation(OsStr::new(program), vec!["ls".into()]).is_err());
        }
    }
}
