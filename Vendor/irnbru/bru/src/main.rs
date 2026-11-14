#[cfg(not(feature = "integrated"))]
use bru::{
    catalog,
    identity::{self, Caller},
    manager::{self, Manager, Result},
    services, vault,
};
#[cfg(not(feature = "integrated"))]
use std::{io::IsTerminal, path::Path};

fn main() {
    if let Err(error) = run() {
        eprintln!("bru: {error}");
        std::process::exit(if bru::cancel::requested() {
            bru::cancel::exit_code()
        } else {
            1
        });
    }
    if bru::cancel::requested() {
        std::process::exit(bru::cancel::exit_code());
    }
}

#[cfg(feature = "integrated")]
fn run() -> bru::manager::Result<()> {
    bru::integrated::run()
}

#[cfg(not(feature = "integrated"))]
fn run() -> Result<()> {
    let caller = Caller::capture()?;
    let mut argv = std::env::args_os();
    let program = argv.next().unwrap_or_default();
    let (brew, raw_args) = bru::cli::invocation(&program, argv.collect())?;
    let execution = raw_args.first().is_some_and(|s| s == "exec");
    let inherited = if execution {
        std::env::vars_os().collect()
    } else {
        Default::default()
    };
    let cwd = std::env::current_dir()?;
    bru::progress::configure();
    identity::sanitize_environment();
    bru::cancel::install()?;
    if execution {
        if raw_args.get(1).is_some_and(|s| s == "--help" || s == "-h") {
            println!(
                "bru exec [+FORMULA...] [--] COMMAND [ARG...]\nInstalls missing core bottles with internal opt links only. -- skips command inference."
            );
            return Ok(());
        }
        let invocation = bru::execute::Invocation::parse(&raw_args[1..])?;
        identity::require_installed()?;
        return bru::execute::run(invocation, &caller, inherited, &cwd);
    }
    let mut args: Vec<String> = raw_args
        .into_iter()
        .map(|s| {
            s.into_string()
                .map_err(|_| "command arguments must be UTF-8")
        })
        .collect::<std::result::Result<_, _>>()?;
    let reinstall = bru::cli::install_options(&mut args);
    match args.as_slice() {
        [] => {
            help(brew);
            return Ok(());
        }
        [arg] if arg == "--help" || arg == "-h" => {
            help(brew);
            return Ok(());
        }
        [arg] if brew && arg == "--prefix" => {
            println!("{}", bru::PREFIX);
            return Ok(());
        }
        [arg] if arg == "--version" || arg == "-v" => {
            println!("bru {}", env!("CARGO_PKG_VERSION"));
            return Ok(());
        }
        [command] if matches!(command.as_str(), "install" | "uninstall" | "plan") => {
            let arguments = if reinstall {
                "--reinstall FORMULA..."
            } else {
                "FORMULA..."
            };
            return Err(
                format!("{command} requires a formula; usage: bru {command} {arguments}").into(),
            );
        }
        [command, names @ ..] if command == "plan" && !names.is_empty() => {
            let progress = bru::progress::Progress::start("resolving package graph…");
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?;
            let packages = runtime.block_on(catalog::Catalog::new()?.resolve(names))?;
            progress.finish();
            for package in packages {
                println!(
                    "{} {}",
                    package.formula.name,
                    package.formula.effective_version()
                );
            }
            println!("No changes made. Hook compatibility is checked during installation.");
            return Ok(());
        }
        _ => (),
    }
    let prefix = Path::new(bru::PREFIX);
    identity::require_installed()?;
    match args.as_slice() {
        [command, flags @ ..] if command == "list" && (flags.is_empty() || flags == ["--all"]) => {
            let installed: Vec<_> = manager::read_state(prefix)?
                .into_iter()
                .filter(|(_, record)| !flags.is_empty() || record.explicit == Some(true))
                .collect();
            let width = installed
                .iter()
                .map(|(name, _)| name.len())
                .max()
                .unwrap_or(0);
            let is_terminal = std::io::stdout().is_terminal();
            for (name, record) in installed {
                if is_terminal {
                    println!("{name:width$}  {}", record.version);
                } else {
                    println!("{name}");
                }
            }
            return Ok(());
        }
        [command] if command == "outdated" => {
            let state = manager::read_state(prefix)?;
            let names = state.keys().cloned().collect::<Vec<_>>();
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?;
            let latest = runtime.block_on(catalog::Catalog::new()?.fetch_all(&names))?;
            for (name, record) in state {
                let latest = &latest[&name];
                if record.outdated(latest) {
                    println!(
                        "{name}\t{} -> {}",
                        record.version,
                        latest.formula.effective_version()
                    );
                }
            }
            return Ok(());
        }
        [command, sub] if command == "services" && sub == "list" => {
            return services::list(prefix, &caller);
        }
        _ => (),
    }
    // Reject unknown commands before locking or contacting the approval service.
    let valid = match args.as_slice() {
        [command, action] if command == "services" && action == "cleanup" => true,
        [command, names @ ..] if matches!(command.as_str(), "install" | "uninstall") => {
            !names.is_empty()
        }
        [command, ..] if command == "upgrade" => true,
        [command, action, _] if command == "services" => matches!(
            action.as_str(),
            "start" | "stop" | "restart" | "run" | "upgrade"
        ),
        _ => false,
    };
    if !valid {
        return Err("unknown command; use bru --help".into());
    }
    caller.require_admin()?;
    let mut manager = Manager::open(prefix)?;
    if !matches!(args[0].as_str(), "install" | "upgrade") {
        manager.progress.phase("checking approval…".into());
        vault::enforce(prefix, &args, &cwd, &manager.progress)?;
    }
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    if !brew && args[0] == "install" {
        manager.progress.phase("finding packages…".into());
        let names = runtime.block_on(bru::cli::install_names(
            &catalog::Catalog::new()?,
            prefix,
            &args[1..],
            bru::cli::choose_formula,
        ))?;
        args.splice(1.., names);
    }
    runtime.block_on(async {
        match args.as_slice() {
            [command, action] if command == "services" && action == "cleanup" => services::cleanup(&mut manager, &caller)?,
            [command, action, all] if command == "services" && all == "--all" && action != "upgrade" => {
                let names = if action == "stop" { services::registered_names(prefix, &caller)? } else { manager.state.iter().filter(|(_, r)| !r.metadata["service"].is_null()).map(|(name, _)| name.clone()).collect() };
                for name in names { services::operate(&mut manager, &caller, action, &name)?; }
            }
            [command, names @ ..] if matches!(command.as_str(), "install" | "upgrade") => {
                let mut names = if names.is_empty() { manager.state.keys().cloned().collect() } else { names.to_vec() };
                manager.progress.phase("resolving package graph…".into());
                let catalog = catalog::Catalog::new()?;
                if command == "upgrade" {
                    let latest = catalog.fetch_all(&names).await?;
                    let mut outdated = Vec::new();
                    for name in names {
                        let package = &latest[&name];
                        let record = manager.state.get(&package.formula.name)
                            .ok_or_else(|| format!("{name} is not installed"))?;
                        if record.outdated(package) { outdated.push(name); }
                    }
                    names = outdated;
                }
                let packages = catalog.resolve(&names).await?;
                let held = services::held(prefix, None)?;
                let mut approval_args = args.clone();
                if reinstall {
                    approval_args.insert(1, "--reinstall".into());
                }
                let approve = |manager: &Manager| {
                    manager.progress.phase("checking approval…".into());
                    vault::enforce(prefix, &approval_args, &cwd, &manager.progress)
                };
                if reinstall {
                    manager.reinstall_with_approval(packages, &held, &names, approve).await?;
                } else {
                    manager.install_with_approval(packages, command == "upgrade", &held, if command == "install" { &names } else { &[] }, approve).await?;
                }
            }
            [command, names @ ..] if command == "uninstall" => {
                let held = services::held(prefix, None)?;
                for name in names { manager.uninstall(name, &held)?; }
            }
            [command, action, name] if command == "services" => {
                if action == "upgrade" {
                    manager.progress.phase("resolving package graph…".into());
                    let packages = catalog::Catalog::new()?.resolve(std::slice::from_ref(name)).await?;
                    let held = services::held(prefix, Some((caller.uid, name)))?;
                    if packages.iter().any(|p| held.contains(&p.formula.name)) {
                        return Err("another managed service shares this dependency closure; stop those services before upgrading".into());
                    }
                    services::operate(&mut manager, &caller, "stop", name)?;
                    let result = manager.install(packages, true, &held, &[]).await;
                    let restart = services::operate(&mut manager, &caller, "start", name);
                    result?;
                    restart?;
                } else { services::operate(&mut manager, &caller, action, name)?; }
            }
            _ => unreachable!(),
        }
        Ok::<(), Box<dyn std::error::Error>>(())
    })?;
    manager.progress.phase("checking for bru updates…".into());
    bru::cancel::check()?;
    bru::updates::check(prefix);
    Ok(())
}

#[cfg(not(feature = "integrated"))]
fn help(brew: bool) {
    let title = if brew {
        "brew compatibility via bru"
    } else {
        "bru — Homebrew bottles for macOS"
    };
    println!("\n{}\n", console::style(title).bold());
    println!("  {}", console::style("Usage").bold());
    println!(
        "    {} COMMAND [ARGS]\n",
        if brew { "bru --brew" } else { "bru" }
    );
    println!("  {}", console::style("Packages").bold());
    for (command, description) in [
        ("install FORMULA...", "Install packages"),
        ("upgrade [FORMULA...]", "Upgrade packages"),
        ("uninstall FORMULA...", "Remove packages"),
        ("list", "List packages"),
        ("outdated", "Show available upgrades"),
    ] {
        println!(
            "    {}\n      {description}",
            console::style(command).cyan()
        );
    }
    if !brew {
        println!("\n  {}", console::style("Run & preview").bold());
        println!(
            "    {}\n      Run a command",
            console::style("exec [+FORMULA...] [--] COMMAND").cyan()
        );
        println!("      Pass arguments after COMMAND.");
        println!("      brx and brux also invoke exec.");
        println!(
            "    {}\n      Preview dependencies",
            console::style("plan FORMULA...").cyan()
        );
    }
    println!("\n  {}", console::style("Services").bold());
    println!("    services list");
    println!("    services start|stop|restart FORMULA");
    println!("    services run|upgrade FORMULA");
    println!("    services cleanup");
    println!("\n  {}", console::style("Options").bold());
    println!("    --help, -h       Show this help");
    println!("    --version, -v    Show version");
    println!("    install --reinstall FORMULA...");
    println!("                    Replace or repair");
    if brew {
        println!("    --prefix        Show install prefix");
        println!("\n  Accepts --formula and core names:");
        println!("    homebrew/core/FORMULA");
        println!("  list includes dependencies.");
    } else {
        println!("    list --all      Include dependencies");
        println!("                    and exec packages");
        println!("\n  Compatibility:");
        println!("    alias brew='bru --brew'");
    }
    println!("\n  Commands accept unique prefixes:");
    println!("    i → install, un → uninstall");
    println!("    up → upgrade, e → exec");
    println!("  ls also means list.");
    println!("\n  Metadata is always fetched fresh.");
    println!("  Download cleanup is automatic.");
    println!("  Official core bottles in /opt/bru.");
    println!("  No taps, casks, or source builds.");
    println!("  Services run as your user.");
    println!("\n  Browse: https://formulae.brew.sh");
    println!("  Update bru: ./scripts/install.sh\n");
}
