use std::ffi::{OsStr, OsString};
use std::path::Path;

// New commands must be chosen carefully to preserve established abbreviations.
const COMMANDS: &[&str] = &[
    "install",
    "uninstall",
    "upgrade",
    "list",
    "outdated",
    "services",
    "exec",
    "plan",
];
const SERVICE_COMMANDS: &[&str] = &[
    "list", "cleanup", "start", "stop", "restart", "run", "upgrade",
];

fn expand(argument: &mut OsString, commands: &[&str]) -> Result<(), String> {
    if argument == "ls" {
        *argument = "list".into();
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
        args.insert(0, "exec".into());
    } else if let Some(first) = args.first_mut() {
        expand(first, COMMANDS)?;
        if first == "services"
            && let Some(action) = args.get_mut(1)
        {
            expand(action, SERVICE_COMMANDS)?;
        }
    }
    Ok(args)
}

/// Compatibility is opt-in; a shell alias must pass --brew because it changes argv[0].
pub fn invocation(
    program: &OsStr,
    mut args: Vec<OsString>,
) -> Result<(bool, Vec<OsString>), String> {
    if Path::new(program)
        .file_name()
        .is_some_and(|s| s == "brx" || s == "brux")
    {
        return Ok((false, normalize(program, args)?));
    }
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
    if !matches!(
        command,
        "install"
            | "uninstall"
            | "upgrade"
            | "list"
            | "outdated"
            | "services"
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
                "install" | "uninstall" | "upgrade" | "list" | "outdated"
            )
        {
            continue;
        }
        if !positional && command == "install" && value == "--reinstall" {
            translated.push(arg);
            continue;
        }
        if value.starts_with('-') && !(command == "services" && value == "--all") {
            return Err(format!("brew compatibility: unsupported option {value:?}"));
        }
        let value = value.strip_prefix("homebrew/core/").unwrap_or(value);
        if value.contains('/') {
            return Err("taps, casks, URLs and local formulae are unsupported; only Homebrew core bottles are supported".into());
        }
        translated.push(value.into());
    }
    if command == "list" && translated.len() == 1 {
        translated.push("--all".into());
    }
    Ok((true, translated))
}

/// Strip install options before formula resolution, retaining the chosen operation.
pub fn install_options(args: &mut Vec<String>) -> bool {
    if args.first().is_none_or(|command| command != "install") {
        return false;
    }
    let reinstall = args.iter().any(|arg| arg == "--reinstall");
    args.retain(|arg| arg != "--reinstall");
    reinstall
}

/// Resolve every request before installation, so an unresolved name cannot leave a partial install.
pub async fn install_names(
    catalog: &crate::catalog::Catalog,
    prefix: &Path,
    names: &[String],
    mut choose: impl FnMut(&str, &[String]) -> crate::manager::Result<String>,
) -> crate::manager::Result<Vec<String>> {
    let mut resolved = Vec::new();
    let mut index = None;
    for name in names {
        crate::policy::core_name(name)?;
        let selected = if let Some(package) = catalog.find(name).await? {
            package.formula.name
        } else {
            if index.is_none() {
                index = Some(crate::execute::executable_index(prefix)?);
            }
            let providers = crate::execute::providers(index.as_deref().unwrap(), name);
            match providers.as_slice() {
                [provider] => provider.clone(),
                [] => choose(name, &catalog.search(name).await?)?,
                _ => choose(name, &providers)?,
            }
        };
        crate::policy::core_name(&selected)?;
        if selected != *name {
            crate::progress::suspend(|| eprintln!("{name} → {selected}"));
        }
        if !resolved.contains(&selected) {
            resolved.push(selected);
        }
    }
    Ok(resolved)
}

pub fn choose_formula(query: &str, candidates: &[String]) -> crate::manager::Result<String> {
    use std::io::{IsTerminal, Write};
    if candidates.is_empty() {
        return Err(
            format!("no formula found for {query:?}; browse https://formulae.brew.sh").into(),
        );
    }
    crate::progress::suspend(|| {
        eprintln!("Choose a formula for {query:?}:");
        for (i, name) in candidates.iter().enumerate() {
            eprintln!("  {}. {name}", i + 1);
        }
        if !std::io::stdin().is_terminal() || !std::io::stderr().is_terminal() {
            return Err(
                "selection requires a terminal; rerun bru install with an exact formula name"
                    .into(),
            );
        }
        eprint!("Number (Enter cancels): ");
        std::io::stderr().flush()?;
        let mut answer = String::new();
        std::io::stdin().read_line(&mut answer)?;
        answer
            .trim()
            .parse::<usize>()
            .ok()
            .and_then(|n| n.checked_sub(1))
            .and_then(|n| candidates.get(n))
            .cloned()
            .ok_or_else(|| "installation cancelled; no formula selected".into())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::ffi::OsStringExt;

    #[test]
    fn expands_unique_prefixes_without_changing_arguments() {
        for command in COMMANDS {
            for length in 1..=command.len() {
                let prefix = &command[..length];
                let tail = OsString::from_vec(vec![0xff]);
                let result = normalize(
                    OsStr::new("bru"),
                    vec![prefix.into(), "list".into(), tail.clone()],
                );
                if COMMANDS
                    .iter()
                    .filter(|other| other.starts_with(prefix))
                    .count()
                    == 1
                {
                    assert_eq!(
                        result.unwrap(),
                        vec![OsString::from(command), "list".into(), tail]
                    );
                } else {
                    assert!(result.unwrap_err().contains("ambiguous"));
                }
            }
        }
    }

    #[test]
    fn rejects_aliases_and_ambiguous_prefixes() {
        for program in ["bru", "brew"] {
            for alias in ["x", "rm", "abv", "", "installl"] {
                assert!(
                    invocation(OsStr::new(program), vec![alias.into()])
                        .unwrap_err()
                        .contains("unknown")
                );
            }
            let error = invocation(OsStr::new(program), vec!["u".into()]).unwrap_err();
            assert!(error.contains("uninstall, upgrade"));
        }
        assert!(
            normalize(OsStr::new("bru"), vec!["s".into(), "st".into()])
                .unwrap_err()
                .contains("start, stop")
        );
        assert_eq!(
            normalize(
                OsStr::new("bru"),
                vec!["s".into(), "sta".into(), "jq".into()]
            )
            .unwrap(),
            ["services", "start", "jq"].map(OsString::from)
        );
        let mut exact = OsString::from("run");
        expand(&mut exact, &["run", "runner"]).unwrap();
        assert_eq!(exact, "run");
    }

    #[test]
    fn short_commands_resolve_to_install_and_upgrade() {
        for program in ["bru", "brew"] {
            for (alias, command) in [("i", "install"), ("up", "upgrade"), ("un", "uninstall")] {
                assert_eq!(
                    invocation(OsStr::new(program), vec![alias.into(), "jq".into()])
                        .unwrap()
                        .1,
                    [command, "jq"].map(OsString::from)
                );
            }
        }
    }

    #[test]
    fn ls_matches_list_in_both_modes_and_services() {
        for program in ["bru", "brew"] {
            for tail in [vec![], vec!["--all"], vec!["jq"]] {
                let args = |command: &str| std::iter::once(command)
                    .chain(tail.iter().copied()).map(OsString::from).collect();
                assert_eq!(
                    invocation(OsStr::new(program), args("ls")),
                    invocation(OsStr::new(program), args("list")),
                );
            }
            assert_eq!(
                invocation(OsStr::new(program), vec!["s".into(), "ls".into()]).unwrap().1,
                ["services", "list"].map(OsString::from),
            );
        }
    }

    #[test]
    fn reinstall_option_preserves_formula_names_in_both_modes() {
        for program in ["bru", "brew"] {
            for input in [
                vec!["install", "--reinstall", "jq", "wget"],
                vec!["i", "jq", "--reinstall", "wget"],
            ] {
                let (_, args) = invocation(
                    OsStr::new(program),
                    input.into_iter().map(OsString::from).collect(),
                )
                .unwrap();
                let mut args: Vec<String> = args
                    .into_iter()
                    .map(|arg| arg.into_string().unwrap())
                    .collect();
                assert!(install_options(&mut args));
                assert_eq!(args, ["install", "jq", "wget"]);
                assert!(!install_options(&mut args));
            }
        }
        let mut args = vec!["upgrade".into(), "--reinstall".into()];
        assert!(!install_options(&mut args));
        assert_eq!(args, ["upgrade", "--reinstall"]);
    }

    #[test]
    fn alternate_names_always_execute_instead_of_dispatching_commands() {
        for program in ["brx", "brux", "/custom/bin/brx", "./brux"] {
            assert_eq!(
                normalize(OsStr::new(program), vec!["ls".into(), "-l".into()]).unwrap(),
                ["exec", "ls", "-l"].map(OsString::from)
            );
            assert_eq!(
                normalize(OsStr::new(program), vec![]).unwrap(),
                [OsString::from("exec")]
            );
        }
        assert_eq!(
            normalize(OsStr::new("not-brx"), vec!["l".into()]).unwrap(),
            [OsString::from("list")]
        );
        assert!(normalize(OsStr::new("bru"), vec![]).unwrap().is_empty());
    }
    #[test]
    fn compatibility_translates_only_supported_syntax() {
        for program in ["brew", "/custom/bin/brew", "bru"] {
            let mut args: Vec<OsString> = ["install", "--formula", "homebrew/core/jq"]
                .map(OsString::from)
                .to_vec();
            if program == "bru" {
                args.insert(0, "--brew".into());
            }
            let (brew, args) = invocation(OsStr::new(program), args).unwrap();
            assert!(brew);
            assert_eq!(args, ["install", "jq"].map(OsString::from));
        }
        assert_eq!(
            invocation(OsStr::new("brew"), vec!["l".into()]).unwrap().1,
            ["list", "--all"].map(OsString::from)
        );
        assert_eq!(
            invocation(OsStr::new("bru"), vec!["l".into()]).unwrap().1,
            ["list"].map(OsString::from)
        );
        for args in [
            vec!["install", "--cask", "firefox"],
            vec!["install", "--HEAD", "jq"],
            vec!["install", "owner/tap/foo"],
            vec!["tap", "owner/tap"],
            vec!["info", "jq"],
            vec!["abv", "jq"],
            vec!["reinstall", "jq"],
            vec!["rm", "jq"],
            vec!["remove", "jq"],
            vec!["upgrade", "--reinstall", "jq"],
            vec!["update"],
            vec!["cleanup"],
            vec!["install", "--ignore-dependencies", "jq"],
            vec!["exec", "jq"],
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
            invocation(OsStr::new("brx"), vec!["--brew".into()]).unwrap(),
            (false, ["exec", "--brew"].map(OsString::from).to_vec())
        );
    }
}
