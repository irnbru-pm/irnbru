//! Resolve a command, prepare its packages, then leave the package identity behind.
use crate::{
    catalog::{self, Package},
    identity::{self, Caller},
    manager::{Manager, Result, State},
    policy, vault,
};
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::{OsStr, OsString};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

pub type Environment = BTreeMap<OsString, OsString>;

#[derive(Debug)]
pub struct Invocation {
    pub packages: Vec<String>,
    pub command: OsString,
    pub args: Vec<OsString>,
    pub infer: bool,
}

impl Invocation {
    pub fn parse(args: &[OsString]) -> Result<Self> {
        let mut packages = Vec::new();
        let mut i = 0;
        while let Some(arg) = args
            .get(i)
            .and_then(|s| s.to_str())
            .and_then(|s| s.strip_prefix('+'))
        {
            policy::core_name(arg)?;
            packages.push(arg.to_owned());
            i += 1;
        }
        let explicit = args.get(i).is_some_and(|s| s == "--");
        if explicit {
            i += 1;
        }
        let command = args
            .get(i)
            .filter(|s| !s.is_empty())
            .ok_or("usage: bru exec [+FORMULA...] [--] COMMAND [ARG...]")?
            .clone();
        if !explicit && command.as_encoded_bytes().starts_with(b"-") {
            return Err(
                "expected a command; use bru exec -- COMMAND for a command starting with '-'"
                    .into(),
            );
        }
        let infer = !explicit && !command.as_encoded_bytes().contains(&b'/');
        Ok(Self {
            packages,
            command,
            args: args[i + 1..].to_vec(),
            infer,
        })
    }
}

/// Homebrew's official database uses `formula[(version)]:command command...`.
pub fn providers(index: &str, command: &str) -> Vec<String> {
    let mut found = Vec::new();
    for line in index.lines() {
        let Some((name, commands)) = line.split_once(':') else {
            continue;
        };
        if !commands.split_whitespace().any(|s| s == command) {
            continue;
        }
        let name = name.split('(').next().unwrap_or(name);
        if policy::core_name(name).is_ok() && !found.iter().any(|s| s == name) {
            found.push(name.to_owned());
        }
    }
    found
}

pub(crate) fn executable_index(prefix: &Path) -> Result<String> {
    let path = prefix.join("var/cache/bru/executables.txt");
    if let Ok(md) = path.metadata()
        && md.modified()?.elapsed().unwrap_or(Duration::MAX) < Duration::from_secs(86400)
    {
        return Ok(std::fs::read_to_string(path)?);
    }
    let output = identity::clean_command("/usr/bin/curl")
        .args([
            "--disable",
            "-fsS",
            "--proto",
            "=https",
            "--connect-timeout",
            "10",
            "--max-time",
            "30",
            "--max-filesize",
            "8388608",
            "https://formulae.brew.sh/api/internal/executables.txt",
        ])
        .stdin(Stdio::null())
        .output()?;
    if !output.status.success() {
        return Err("cannot fetch Homebrew's executable index".into());
    }
    let text = String::from_utf8(output.stdout)?;
    if !text.lines().any(|s| s.starts_with("jq:")) {
        return Err("invalid executable index".into());
    }
    std::fs::create_dir_all(path.parent().unwrap())?;
    let mut file = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
    use std::io::Write;
    file.write_all(text.as_bytes())?;
    file.persist(path)?;
    Ok(text)
}

/// Reuse installed versions and metadata; execution never implicitly upgrades.
pub async fn resolve(
    catalog: &catalog::Catalog,
    names: &[String],
    state: &State,
) -> Result<(Vec<String>, Vec<Package>)> {
    let mut packages = BTreeMap::new();
    let mut aliases = BTreeMap::new();
    let mut pending = names.to_vec();
    while !pending.is_empty() {
        let names: BTreeSet<_> = std::mem::take(&mut pending)
            .into_iter()
            .filter(|n| !aliases.contains_key(n))
            .collect();
        let mut batch = BTreeMap::new();
        let mut missing = Vec::new();
        for name in names {
            policy::core_name(&name)?;
            let installed = state.get(&name).or_else(|| {
                state.values().find(|r| {
                    ["aliases", "oldnames"].iter().any(|key| {
                        r.metadata[key]
                            .as_array()
                            .is_some_and(|a| a.iter().any(|v| v.as_str() == Some(&name)))
                    })
                })
            });
            if let Some(record) = installed {
                batch.insert(
                    name,
                    catalog::parse(&serde_json::to_vec(&record.metadata)?)?,
                );
            } else {
                missing.push(name);
            }
        }
        batch.extend(catalog.fetch_all(&missing).await?);
        for (name, package) in batch {
            let canonical = package.formula.name.clone();
            aliases.insert(name, canonical.clone());
            aliases.insert(canonical.clone(), canonical.clone());
            if let std::collections::btree_map::Entry::Vacant(entry) = packages.entry(canonical) {
                pending.extend(package.formula.runtime_dependencies());
                entry.insert(package);
            }
            if packages.len() > 2048 {
                return Err("dependency graph is unexpectedly large".into());
            }
        }
    }
    let roots: Vec<_> = names.iter().map(|n| aliases[n].clone()).collect();
    let formulas = packages
        .iter()
        .map(|(n, p)| (n.clone(), p.formula.clone()))
        .collect();
    let order = zb_core::resolve_closure(&roots, &formulas)?;
    Ok((
        roots,
        order
            .into_iter()
            .map(|n| packages.remove(&n).unwrap())
            .collect(),
    ))
}

fn keg(prefix: &Path, name: &str, state: &State) -> PathBuf {
    prefix.join("pkg").join(name).join(&state[name].version)
}

fn command_in(paths: &[PathBuf], command: &OsStr) -> Option<PathBuf> {
    paths
        .iter()
        .flat_map(|p| [p.join("bin").join(command), p.join("sbin").join(command)])
        .find(|p| {
            p.metadata()
                .is_ok_and(|md| md.is_file() && md.permissions().mode() & 0o111 != 0)
        })
}

pub fn environment(kegs: &[PathBuf], mut env: Environment) -> Result<Environment> {
    for (key, suffixes) in [
        ("PATH", &["bin", "sbin"][..]),
        ("MANPATH", &["man", "share/man"][..]),
        ("PKG_CONFIG_PATH", &["lib/pkgconfig", "share/pkgconfig"][..]),
        ("LIBRARY_PATH", &["lib", "lib64"][..]),
        ("LD_LIBRARY_PATH", &["lib", "lib64"][..]),
        ("DYLD_FALLBACK_LIBRARY_PATH", &["lib", "lib64"][..]),
        ("CPATH", &["include"][..]),
        ("XDG_DATA_DIRS", &["share"][..]),
        ("ACLOCAL_PATH", &["share/aclocal"][..]),
        ("CMAKE_PREFIX_PATH", &[""][..]),
    ] {
        let mut paths: Vec<_> = kegs
            .iter()
            .flat_map(|k| suffixes.iter().map(move |s| k.join(s)))
            .filter(|p| p.is_dir())
            .collect();
        if paths.is_empty() {
            continue;
        }
        if let Some(inherited) = env.get(OsStr::new(key)) {
            paths.extend(std::env::split_paths(inherited));
        } else {
            match key {
                "PATH" => {
                    paths.extend(["/usr/bin", "/bin", "/usr/sbin", "/sbin"].map(PathBuf::from))
                }
                "MANPATH" => paths.push(PathBuf::from("")), // retain system defaults
                "XDG_DATA_DIRS" => {
                    paths.extend(["/usr/local/share", "/usr/share"].map(PathBuf::from))
                }
                "DYLD_FALLBACK_LIBRARY_PATH" => {
                    paths.extend(["/usr/local/lib", "/usr/lib"].map(PathBuf::from))
                }
                _ => (),
            }
        }
        let mut seen = BTreeSet::new();
        paths.retain(|p| seen.insert(p.clone()));
        env.insert(key.into(), std::env::join_paths(paths)?);
    }
    if !env.contains_key(OsStr::new("SSL_CERT_FILE"))
        && let Some(cert) = kegs
            .iter()
            .map(|k| k.join("etc/ca-certificates/cert.pem"))
            .find(|p| p.is_file())
    {
        env.insert("SSL_CERT_FILE".into(), cert.into_os_string());
    }
    Ok(env)
}

pub fn run(
    invocation: Invocation,
    caller: &Caller,
    inherited: Environment,
    cwd: &Path,
) -> Result<()> {
    let mut command = prepare(Path::new(crate::PREFIX), invocation, caller, inherited, cwd)?;
    let error = command.exec();
    eprintln!("bru: could not execute command: {error}");
    std::process::exit(if error.kind() == std::io::ErrorKind::NotFound {
        127
    } else {
        126
    });
}

fn prepare(
    prefix: &Path,
    invocation: Invocation,
    caller: &Caller,
    inherited: Environment,
    cwd: &Path,
) -> Result<Command> {
    caller.require_admin()?;
    let mut manager = Manager::open(prefix)?;
    manager.progress.phase("resolving package graph…".into());
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    let catalog = catalog::Catalog::new()?;
    let mut names = invocation.packages.clone();
    let (mut roots, mut packages) = runtime.block_on(resolve(&catalog, &names, &manager.state))?;
    let explicit_kegs: Vec<_> = roots
        .iter()
        .filter(|n| manager.state.contains_key(*n))
        .map(|n| keg(prefix, n, &manager.state))
        .collect();
    let mut provider = None;
    if invocation.infer && command_in(&explicit_kegs, &invocation.command).is_none() {
        let command = invocation
            .command
            .to_str()
            .ok_or("command inference requires a UTF-8 name; use -- to search PATH")?;
        manager.progress.phase("looking up executable…".into());
        let index = executable_index(prefix)?;
        let matches = providers(&index, command);
        // Match brew exec: explicit providers first, then installed, then database order.
        let selected = matches
            .iter()
            .find(|n| roots.contains(n))
            .or_else(|| matches.iter().find(|n| manager.state.contains_key(*n)))
            .or_else(|| matches.first())
            .ok_or_else(|| {
                format!("no Homebrew formula provides {command}; use +FORMULA or -- COMMAND")
            })?
            .clone();
        names.push(selected.clone());
        manager.progress.phase("resolving package graph…".into());
        (roots, packages) = runtime.block_on(resolve(&catalog, &names, &manager.state))?;
        provider = Some(selected);
    }
    let missing: Vec<_> = packages
        .iter()
        .filter(|p| !manager.state.contains_key(&p.formula.name))
        .map(|p| p.formula.name.clone())
        .collect();
    if !missing.is_empty() {
        let mut approval = vec!["install".into()];
        approval.extend(missing);
        // AV approves package installation, not arbitrary user-level execution.
        manager.progress.phase("checking approval…".into());
        vault::enforce(prefix, &approval, cwd, &manager.progress)?;
    }
    let closure: Vec<_> = packages.iter().map(|p| p.formula.name.clone()).collect();
    runtime.block_on(manager.install_for_exec(packages))?;
    drop(runtime);
    let mut ordered = roots;
    ordered.extend(closure);
    let mut seen = BTreeSet::new();
    ordered.retain(|n| seen.insert(n.clone()));
    let kegs: Vec<_> = ordered
        .iter()
        .map(|n| keg(prefix, n, &manager.state))
        .collect();
    let executable = if let Some(provider) = provider {
        command_in(
            &[keg(prefix, &provider, &manager.state)],
            &invocation.command,
        )
        .ok_or("selected formula does not contain the requested executable")?
        .into_os_string()
    } else if invocation.infer {
        command_in(&kegs, &invocation.command)
            .ok_or("requested packages do not contain the command")?
            .into_os_string()
    } else {
        invocation.command
    };
    let env = environment(&kegs, inherited)?;
    drop(manager); // Do not hold the package transaction lock while user code runs.
    let mut command = user_command(&executable, &invocation.args, caller, env);
    command.current_dir(cwd);
    Ok(command)
}

/// Caller-controlled environment is installed only for code running as that caller.
pub fn user_command(
    program: &OsStr,
    args: &[OsString],
    caller: &Caller,
    env: Environment,
) -> Command {
    let mut command = Command::new(program);
    command.env_clear().args(args);
    caller.as_user(&mut command);
    command.envs(env);
    command
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::ffi::OsStringExt;

    #[test]
    fn parses_packages_and_preserves_command_arguments() {
        let argv = [
            "+node",
            "+openssl@3",
            "node",
            "-e",
            "console.log('+not-a-package')",
        ]
        .map(OsString::from);
        let parsed = Invocation::parse(&argv).unwrap();
        assert_eq!(parsed.packages, ["node", "openssl@3"]);
        assert!(parsed.infer);
        assert_eq!(parsed.args, argv[3..]);
        let bytes = OsString::from_vec(vec![0xff]);
        let parsed = Invocation::parse(&["--".into(), "./local".into(), bytes.clone()]).unwrap();
        assert!(!parsed.infer);
        assert_eq!(parsed.args, [bytes]);
        assert!(Invocation::parse(&[]).is_err());
        assert!(Invocation::parse(&["+../bad".into(), "echo".into()]).is_err());
        assert!(Invocation::parse(&["+node".into()]).is_err());
    }

    #[test]
    fn parses_homebrew_index_without_substring_or_path_matches() {
        let index = "ripgrep:rg\nother(1.0):rgrep rg\n../bad:rg\nripgrep:rg\nnode:node npm npx\n";
        assert_eq!(providers(index, "rg"), ["ripgrep", "other"]);
        assert_eq!(providers(index, "npm"), ["node"]);
        assert!(providers(index, "rip").is_empty());
    }

    #[test]
    fn environment_is_scoped_and_preserves_user_values() {
        let root = tempfile::tempdir().unwrap();
        let keg = root.path().join("keg");
        for dir in [
            "bin",
            "lib",
            "include",
            "share/pkgconfig",
            "etc/ca-certificates",
        ] {
            std::fs::create_dir_all(keg.join(dir)).unwrap();
        }
        std::fs::write(keg.join("etc/ca-certificates/cert.pem"), "certificate").unwrap();
        let env = environment(
            std::slice::from_ref(&keg),
            BTreeMap::from([
                ("PATH".into(), "/custom/bin:/usr/bin".into()),
                ("MY_VAR".into(), "hello".into()),
                ("SSL_CERT_FILE".into(), "/custom/cert".into()),
            ]),
        )
        .unwrap();
        assert_eq!(
            env[OsStr::new("PATH")],
            std::env::join_paths([keg.join("bin"), "/custom/bin".into(), "/usr/bin".into()])
                .unwrap()
        );
        assert_eq!(env[OsStr::new("MY_VAR")], "hello");
        assert_eq!(env[OsStr::new("SSL_CERT_FILE")], "/custom/cert");
        assert_eq!(env[OsStr::new("CPATH")], keg.join("include"));
        let env = environment(std::slice::from_ref(&keg), BTreeMap::new()).unwrap();
        assert_eq!(
            env[OsStr::new("SSL_CERT_FILE")],
            keg.join("etc/ca-certificates/cert.pem")
        );
    }

    #[test]
    fn user_command_preserves_stdin_environment_arguments_and_status() {
        let caller = Caller::capture().unwrap();
        let mut command = user_command(OsStr::new("/bin/sh"), &["-c".into(),
            "test \"$(id -u)\" = \"$EXPECTED_UID\" && test \"$(id -g)\" = \"$EXPECTED_GID\" || exit 99; read input; printf '%s:%s:%s' \"$TEST_VALUE\" \"$input\" \"$1\"; exit 23".into(), "sh".into(), "a b;$literal".into()], &caller,
            BTreeMap::from([("PATH".into(), "/usr/bin:/bin".into()), ("TEST_VALUE".into(), "inherited".into()),
                ("EXPECTED_UID".into(),caller.uid.to_string().into()), ("EXPECTED_GID".into(),caller.gid.to_string().into())]));
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        use std::io::Write;
        child.stdin.take().unwrap().write_all(b"input\n").unwrap();
        let output = child.wait_with_output().unwrap();
        assert_eq!(output.status.code(), Some(23));
        assert_eq!(output.stdout, b"inherited:input:a b;$literal");
    }
    #[test]
    fn resolves_cached_command_and_executes_without_publishing_or_holding_lock() {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path().canonicalize().unwrap();
        let keg = prefix.join("pkg/fixture/1");
        std::fs::create_dir_all(keg.join("bin")).unwrap();
        std::fs::create_dir_all(prefix.join("var/cache/bru")).unwrap();
        std::fs::write(
            prefix.join("var/cache/bru/executables.txt"),
            "jq:jq\nfixture:mycmd\n",
        )
        .unwrap();
        let program = keg.join("bin/mycmd");
        std::fs::write(
            &program,
            "#!/bin/sh\nprintf '%s:%s' \"$FROM_USER\" \"$1\"\nexit 17\n",
        )
        .unwrap();
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
        let hash = "a".repeat(64);
        let metadata = serde_json::json!({"name":"fixture", "tap":"homebrew/core", "dependencies":[],
            "versions":{"stable":"1"}, "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation",
            "sha256":hash,"url":format!("https://ghcr.io/v2/homebrew/core/fixture/blobs/sha256:{hash}")}}}}});
        let mut manager = Manager::open(&prefix).unwrap();
        manager
            .commit(BTreeMap::from([(
                "fixture".into(),
                crate::manager::Record {
                    version: "1".into(),
                    sha256: hash,
                    metadata,
                    linked: false,
                    explicit: Some(false),
                    links: BTreeMap::from([(prefix.join("opt/fixture"), keg)]),
                },
            )]))
            .unwrap();
        drop(manager);
        let mut caller = Caller::capture().unwrap();
        caller.administrator = true; // Temporary prefix: no system installation or privilege gain.
        let invocation = Invocation::parse(&["mycmd".into(), "literal ; argument".into()]).unwrap();
        let mut command = prepare(
            &prefix,
            invocation,
            &caller,
            BTreeMap::from([("FROM_USER".into(), "preserved".into())]),
            &prefix,
        )
        .unwrap();
        // Opening this manager would block if preparation retained the transaction lock.
        let manager = Manager::open(&prefix).unwrap();
        assert!(!manager.state["fixture"].linked);
        assert!(!prefix.join("bin/mycmd").exists());
        drop(manager);
        let output = command.output().unwrap();
        assert_eq!(output.stdout, b"preserved:literal ; argument");
        assert_eq!(output.status.code(), Some(17));
    }
}
