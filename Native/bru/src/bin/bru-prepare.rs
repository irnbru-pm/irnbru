fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run() -> bru::Result<()> {
    let parent = unsafe { libc::getppid() };
    let mut args = std::env::args().skip(1);
    let mut output = args
        .next()
        .ok_or("usage: bru-prepare NEW-DIRECTORY FORMULA...")?;
    if output == "--tap-invocation" { return bru::tap::invocation::child(&args.collect::<Vec<_>>()); }
    if output == "--tap-completion" {
        return bru::tap::completion::child(args.collect());
    }
    if output == "--check-migration" {
        let names: Vec<_> = args.collect();
        let failures = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(bru::catalog::Catalog::new()?.migration_failures(&names))?;
        println!("{}", serde_json::to_string(&failures)?);
        return Ok(());
    }
    let replay_revision = if output == "--replay-tap" {
        let rev = args.next().ok_or("missing tap revision")?;
        if rev.len() != 40 || !rev.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("expected a full tap commit".into());
        }
        output = args.next().ok_or("missing replay destination")?;
        Some(rev)
    } else { None };
    let isolated = output == "--isolated";
    if isolated && replay_revision.is_some() { return Err("replay requires standalone staging".into()); }
    if isolated && cfg!(feature = "survey-direct-exec") {
        return Err("direct execution survey requires standalone preparation".into());
    }
    if isolated {
        output = args.next().ok_or("missing isolated job")?;
    }
    let mut args = args.peekable();
    let mut pins = std::collections::BTreeMap::new();
    while replay_revision.is_some() && args.peek().is_some_and(|x| x == "--pin") {
        args.next();
        let pin = args.next().ok_or("missing dependency pin")?;
        let (tap, rev) = pin.split_once('=').ok_or("expected tap=commit")?;
        if bru::tap::homebrew::store_name(&format!("{tap}/pkg")).is_none() || rev.len() != 40 ||
            !rev.bytes().all(|b| b.is_ascii_hexdigit()) || pins.insert(tap.to_owned(),rev.to_owned()).is_some() { return Err("invalid dependency pin".into()); }
    }
    let names = args.collect::<Vec<_>>();
    let output_path = std::path::PathBuf::from(&output);
    let stage_root = if isolated {
        output_path.join("output")
    } else {
        output_path
    };
    let mut commands = bru::tap::completion::Commands::default();
    if replay_revision.is_some() && (names.len() != 1 || bru::tap::homebrew::qualified(&names[0]).is_none()) {
        return Err("replay requires one qualified formula".into());
    }
    commands.formulas.replay_revision = replay_revision;
    commands.formulas.replay_pins = pins;
    for name in &names {
        if bru::tap::homebrew::qualified(name).is_some() {
            if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() } {
                return Err("formula preparation requires unprivileged identity".into());
            }
            commands.formulas.start(&stage_root, name)?;
        }
    }
    commands.formulas.reserve_dependencies(&stage_root)?;
    let mut pending: Vec<_> = names
        .iter()
        .filter_map(|name| bru::tap::by_store(name))
        .collect();
    let mut resolved = std::collections::BTreeSet::new();
    while let Some(tap) = pending.pop() {
        if !resolved.insert(tap.store) {
            continue;
        }
        if unsafe { libc::geteuid() == 0 || libc::getuid() != libc::geteuid() } {
            return Err("tap resolution requires an unprivileged worker".into());
        }
        if isolated && unsafe { libc::fcntl(3, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        // Resolve and validate the whole reviewed tap closure before the
        // network worker loses permission to launch Ruby or completion runners.
        let package = tap.package()?;
        pending.extend(
            package
                .formula
                .runtime_dependencies()
                .iter()
                .filter_map(|dep| bru::tap::by_store(dep)),
        );
        if bru::tap::completion::pin(tap.store).is_some() {
            commands.start(&stage_root, tap.store)?;
        }
    }
    if isolated {
        bru::preparation_sandbox::enter(std::path::Path::new(&output))?;
        output = format!("{output}/output");
    }
    if names.is_empty() {
        return Err("at least one formula is required".into());
    }
    bru::cancel::install()?;
    if isolated {
        if parent <= 1
            || unsafe { libc::getppid() } != parent
            || unsafe { libc::getpgrp() } != unsafe { libc::getpid() }
        {
            return Err("preparation parent disappeared".into());
        }
        // Keep the daemon's job lock alive until this process exits, but never
        // pass it to relocation tools. Stop if the daemon disappears.
        unsafe {
            if libc::fcntl(3, libc::F_SETFD, libc::FD_CLOEXEC) < 0 {
                return Err(std::io::Error::last_os_error().into());
            }
        }
        std::thread::spawn(move || {
            loop {
                std::thread::sleep(std::time::Duration::from_millis(100));
                if unsafe { libc::getppid() } != parent {
                    unsafe {
                        libc::kill(-libc::getpgrp(), libc::SIGKILL);
                        libc::_exit(125);
                    }
                }
            }
        });
    }
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(bru::preparation::prepare(
            &names,
            std::path::Path::new(&output),
            &mut commands,
        ))
}
