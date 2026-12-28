fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

fn run() -> bru::Result<()> {
    let parent = unsafe { libc::getppid() };
    let mut args = std::env::args().skip(1);
    if std::env::var_os("IRNBRU_CARGO_SHIM").is_some() {
        return bru::preparation::cargo_shim(&args.collect::<Vec<_>>());
    }
    let mut output = args
        .next()
        .ok_or("usage: bru-prepare NEW-DIRECTORY FORMULA...")?;
    if output == "--package-query" {
        return bru::integrated::query();
    }
    if output == "tap" {
        let args = args.collect::<Vec<_>>();
        if let [preview, name, formula, archive, destination] = args.as_slice() && preview == "preview" {
            bru::catalog::use_checkout_catalog()?;
            return bru::tap::homebrew::preview(name, formula.as_ref(), archive.as_ref(), destination.as_ref());
        }
        return Err("invalid tap preview".into());
    }
    if output == "--cargo-offline" {
        let job = args.next().ok_or("missing offline Cargo job")?;
        if args.next().is_some() { return Err("unexpected offline Cargo arguments".into()); }
        return bru::preparation::compile_cargo_job(std::path::Path::new(&job));
    }
    if output == "--tap-build" { return bru::tap::build::child(&args.collect::<Vec<_>>()); }
    if output == "--tap-python" { return bru::tap::python::child(&args.collect::<Vec<_>>()); }
    if output == "--tap-npm" { return bru::tap::npm::child(&args.collect::<Vec<_>>()); }
    if output == "--tap-invocation" {
        return bru::tap::invocation::child(&args.collect::<Vec<_>>());
    }
    if output == "--check-core-post-install" {
        let snapshot = args.next().map(std::path::PathBuf::from);
        if args.next().is_some() {
            return Err("usage: bru-prepare --check-core-post-install [CATALOG.json]".into());
        }
        let report = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(bru::catalog::Catalog::new()?.check_core_post_install(
                snapshot.as_deref(),
                std::path::Path::new("Native/bru/preparation/core-post-install/pins.json"),
            ))?;
        println!("{}", serde_json::to_string_pretty(&report)?);
        return if report.has_changes() {
            Err("Homebrew core post-install changes require review".into())
        } else {
            Ok(())
        };
    }
    if output == "--check-migration" {
        bru::catalog::use_checkout_catalog()?;
        let names: Vec<_> = args.collect();
        let failures = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(bru::catalog::Catalog::new()?.migration_failures(&names))?;
        println!("{}", serde_json::to_string(&failures)?);
        return Ok(());
    }
    // Unprivileged integration replay. It has no installer channel, so any
    // unplanned input must still receive an exact reply on stdin.
    let migration = output == "--replay-migration";
    if migration {
        output = args.next().ok_or("missing replay destination")?;
        if output == "--isolated" || output.starts_with("--") { return Err("invalid replay destination".into()); }
    }
    let resolve_only = output == "--resolve-tap";
    let replay_revision = if output == "--replay-tap" || resolve_only {
        let rev = args.next().ok_or("missing tap revision")?;
        if rev.len() != 40 || !rev.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("expected a full tap commit".into());
        }
        if !resolve_only {
            output = args.next().ok_or("missing replay destination")?;
        }
        Some(rev)
    } else {
        None
    };
    let isolated = output == "--isolated";
    if isolated && replay_revision.is_some() {
        return Err("replay requires standalone staging".into());
    }
    if isolated {
        // None of the runtime validation or sandbox setup subprocesses inherits the job lock.
        if unsafe { libc::fcntl(3, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        bru::catalog::receive_catalog(std::io::stdin().lock())?;
        output = args.next().ok_or("missing isolated job")?;
    } else {
        bru::catalog::use_checkout_catalog()?;
    }
    let mut args = args.peekable();
    let mut pins = std::collections::BTreeMap::new();
    while (migration || replay_revision.is_some()) && args.peek().is_some_and(|x| x == "--pin") {
        args.next();
        let pin = args.next().ok_or("missing dependency pin")?;
        let (tap, rev) = pin.split_once('=').ok_or("expected tap=commit")?;
        if bru::tap::homebrew::store_name(&format!("{tap}/pkg")).is_none()
            || rev.len() != 40
            || !rev.bytes().all(|b| b.is_ascii_hexdigit())
            || pins.insert(tap.to_owned(), rev.to_owned()).is_some()
        {
            return Err("invalid dependency pin".into());
        }
    }
    let review_downloads = replay_revision.is_some() && !resolve_only && args.peek().is_some_and(|x| x == "--review-downloads");
    if review_downloads { args.next(); }
    let review_inputs = replay_revision.is_some() && !resolve_only && args.peek().is_some_and(|x| x == "--review-inputs");
    if review_inputs { args.next(); }
    let names = args.collect::<Vec<_>>();
    let output_path = std::path::PathBuf::from(&output);
    let cargo_job = isolated && output_path.join("cargo-request.json").is_file();
    let stage_root = if isolated {
        output_path.join("output")
    } else {
        output_path
    };
    let mut commands = bru::tap::homebrew::Jobs::default();
    if replay_revision.is_some()
        && (names.len() != 1 || bru::tap::homebrew::qualified(&names[0]).is_none())
    {
        return Err("replay requires one qualified formula".into());
    }
    if resolve_only {
        let name = bru::tap::homebrew::qualified(&names[0]).ok_or("invalid replay identity")?;
        pins.insert(name.rsplit_once('/').unwrap().0.to_owned(), replay_revision.unwrap());
        let target = tokio::runtime::Builder::new_current_thread().enable_all().build()?
            .block_on(bru::tap::redirect::resolve(&bru::catalog::Catalog::new()?, &name, Some(&pins)))?;
        println!("{}", serde_json::to_string(&target)?);
        return Ok(());
    }
    commands.batch = migration;
    commands.review_downloads = migration || review_downloads;
    commands.review_inputs = migration || review_inputs;
    commands.replay_revision = replay_revision;
    commands.replay_pins = pins;
    for name in &names {
        if bru::tap::homebrew::qualified(name).is_some() {
            if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() } {
                return Err("formula preparation requires unprivileged identity".into());
            }
            commands.start(&stage_root, name).map_err(|e| format!("Affected packages: {name}\n{e}"))?;
        }
    }
    if let Err(error) = commands.reserve_dependencies(&stage_root) {
        let taps = names.iter().filter(|name| bru::tap::homebrew::qualified(name).is_some())
            .cloned().collect::<Vec<_>>();
        if taps.is_empty() { return Err(error); }
        return Err(format!("Affected packages: {}\n{error}", taps.join(", ")).into());
    }
    let cargo_compiler = if cargo_job { bru::preparation::start_cargo_compiler(std::path::Path::new(&output))? } else { None };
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
    if cargo_job {
        return bru::preparation::prepare_cargo_job(stage_root.parent().ok_or("missing Cargo workspace")?, &names, cargo_compiler);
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
