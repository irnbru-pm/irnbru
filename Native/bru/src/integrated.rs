//! The existing Rust CLI/resolver with publication delegated to IrnBru, never a local publisher.
// A closed display pipe must not cancel the rest of a multi-package operation.
// Handle only stdout writes here so internal pipes and command failures still surface.
fn display_result(result: std::io::Result<()>) -> std::io::Result<()> {
    match result {
        Err(e) if e.kind() == std::io::ErrorKind::BrokenPipe => Ok(()),
        other => other,
    }
}

macro_rules! outln {
    ($($args:tt)*) => {{
        use std::io::Write as _;
        $crate::integrated::display_result(writeln!(std::io::stdout(), $($args)*))?
    }};
}

mod cargo;
mod go;
mod uv;
mod install_names;
mod inventory;
mod services;
mod rustup;

use crate::{
    Result,
    catalog::Catalog,
    cli, policy,
};
use serde_json::Value;
use std::ffi::{CStr, CString};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

unsafe extern "C" {
    fn bru_initial_major(installed: *const libc::c_char, candidate: *const libc::c_char) -> i64;
    fn bru_major_upgrade_deadline(package: *const libc::c_char, major: i64, timestamp: *const libc::c_char) -> f64;
    fn bru_defer_major_upgrades() -> bool;
    fn bru_script_run(count: i32, arguments: *const *const libc::c_char) -> i32;
    fn bru_package_request(
        operation: *const libc::c_char,
        name: *const libc::c_char,
    ) -> *mut libc::c_char;
}

#[derive(Debug)]
struct PackageServiceFailure(String);
impl std::fmt::Display for PackageServiceFailure {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { self.0.fmt(formatter) }
}
impl std::error::Error for PackageServiceFailure {}

fn helper_setup_needed(message: &str, background: bool) -> bool {
    !background && (message == "Installer unavailable."
        || message == "Installer disconnected."
        || message == "Package service unavailable. Open the current IrnBru app."
        || message.starts_with("Installer disconnected; installation review canceled.")
        || message.starts_with("Cannot connect to the IrnBru installer."))
}

pub fn offer_helper_setup(error: &(dyn std::error::Error + 'static)) -> bool {
    let Some(error) = error.downcast_ref::<PackageServiceFailure>() else { return false };
    if !helper_setup_needed(&error.0, std::env::args_os().any(|arg| arg == "--check-homebrew-updates")) { return false; }
    // The URL requests a setup dialog only; it carries no command or authorization.
    std::process::Command::new("/usr/bin/open")
        .args(["-a", "/Applications/IrnBru.app", "irnbru://setup-helper"])
        .stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null())
        .status().is_ok_and(|status| status.success())
}

fn request(operation: &str, name: &str) -> Result<Value> {
    let operation = CString::new(operation)?;
    let name = CString::new(name)?;
    let pointer = unsafe { bru_package_request(operation.as_ptr(), name.as_ptr()) };
    if pointer.is_null() {
        return Err("cannot allocate package response".into());
    }
    let result = serde_json::from_slice(unsafe { CStr::from_ptr(pointer).to_bytes() });
    unsafe {
        libc::free(pointer.cast());
    }
    let value: Value = result?;
    if let Some(error) = value["error"].as_str() {
        return Err(Box::new(PackageServiceFailure(error.to_owned())));
    }
    Ok(value)
}

pub fn require_normal_user() -> Result<()> {
    if unsafe {
        libc::getuid() == 0
            || libc::getuid() != libc::geteuid()
            || libc::getgid() != libc::getegid()
    } {
        return Err("run bru as your normal user, without sudo or setuid".into());
    }
    Ok(())
}

pub fn run() -> Result<()> {
    let mut argv = std::env::args_os();
    let program = argv.next().unwrap_or_default();
    if let Some(tool) = Path::new(&program).file_name().filter(|t| *t == "uv" || *t == "uvx") {
        return uv::run(tool, argv.collect());
    }
    if std::path::Path::new(&program).file_name().is_some_and(|name| name == "go") {
        return go::run(argv.collect());
    }
    require_normal_user()?;
    if let Some(tool) = std::path::Path::new(&program).file_name().and_then(|n|n.to_str()).filter(|n|crate::rustup::PROXIES.contains(n)) {
        return rustup::run(tool,argv.collect());
    }
    if let Some(tool @ ("npm" | "npx")) = std::path::Path::new(&program).file_name().and_then(|name| name.to_str()) {
        use std::os::unix::process::CommandExt;
        let error = std::process::Command::new("/opt/bru/opt/node/bin/node")
            .args(["--input-type=commonjs", "-e", concat!(include_str!("integrated/npm-selection.cjs"), "\n", include_str!("integrated/npm.cjs")), "--", tool])
            .args(argv)
            .exec();
        return Err(format!("cannot launch Node for {tool}: {error}").into());
    }
    let (_, args) = cli::invocation(&program, argv.collect())?;
    // Git invokes its OpenPGP program directly for both signing and verification.
    let git_openpgp = match args.as_slice() {
        [status, sign, _key] => status == "--status-fd=2" && sign == "-bsau",
        [format, status, verify, _signature, input] => {
            format == "--keyid-format=long" && status == "--status-fd=1" && verify == "--verify" && input == "-"
        }
        _ => false,
    };
    if git_openpgp {
        use std::os::unix::process::CommandExt;
        let error = std::process::Command::new("/Applications/IrnBru.app/Contents/MacOS/bru-gpg")
            .args(&args)
            .exec();
        return Err(format!("cannot launch the IrnBru GPG adapter: {error}").into());
    }
    if matches!(args.first().and_then(|arg| arg.to_str()), Some("bless" | "run" | "unbless" | "secret")) {
        let arguments = args.iter().map(|arg| CString::new(arg.as_bytes())).collect::<std::result::Result<Vec<_>, _>>()?;
        let pointers = arguments.iter().map(|arg| arg.as_ptr()).collect::<Vec<_>>();
        let status = unsafe { bru_script_run(pointers.len().try_into()?, pointers.as_ptr()) };
        std::process::exit(status);
    }
    let args = args
        .into_iter()
        .map(|a| a.into_string().map_err(|_| "arguments must be UTF-8"))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    let mut args = args;
    let allow_running = args.first().is_some_and(|arg| arg == "upgrade") && args.iter().any(|arg| arg == "--allow-running");
    if allow_running { args.retain(|arg| arg != "--allow-running"); }
    let upgrade = |operation: &str, name: &str| {
        if allow_running { request(&format!("{operation}-running"), name) } else { request(operation, name) }
    };
    if matches!(args.first().map(String::as_str), Some("upgrade" | "uninstall" | "cleanup" | "list" | "--prefix" | "plan")) {
        let installing = args[0] == "plan";
        let opt = Path::new(crate::PREFIX).join("opt");
        for name in args.iter_mut().skip(1) {
            if let Some(core) = name.strip_prefix("homebrew/core/") { *name = core.to_owned(); }
            if !installing && let Some(path) = name.strip_prefix("go/").filter(|p| crate::go::package_path(p)) {
                *name = crate::go::store_name(path);
            } else if !installing && let Some(krate) = name.strip_prefix("cargo/").filter(|n| crate::cargo_tool::crate_name(n)) {
                *name = format!("cargo.{krate}");
            } else if let Some(store) = tap_argument(name, installing, &opt, resolve_tap_redirect)? {
                *name = store;
            }
        }
    }
    match args.as_slice() {
        [route, params @ ..] if route == "--tap-build" => return crate::tap::build::child(params),
        [route, params @ ..] if route == "--tap-python" => return crate::tap::python::child(params),
        [route, params @ ..] if route == "--tap-npm" => return crate::tap::npm::child(params),
        [route, params @ ..] if route == "--tap-invocation" => return crate::tap::invocation::child(params),
        [route, action, specs @ ..] if route == "--npm" && !specs.is_empty() => {
            for spec in specs {
                let (op, name) = match action.as_str() {
                    "install" => ("bottle-install", format!("npm:{spec}")),
                    "uninstall" => ("uninstall", format!("npm.{}", spec.replace('/', "+"))),
                    _ => return Err("invalid npm operation".into()),
                };
                let reply = request(op, &name)?;
                outln!("{}", reply["result"].as_str().ok_or("invalid npm installation reply")?);
            }
        }
        [route, name, version, generation] if route == "--service-exec" => return services::execute(name, version, generation),
        [command, params @ ..] if command == "services" => return services::run(params),
        [] => help()?,
        [command] if command == "doctor" => crate::doctor::run()?,
        [flag] if flag == "--help" || flag == "-h" => help()?,
        [flag] if flag == "--version" || flag == "-v" => {
            outln!("bru {}", include_str!("../../../VERSION").trim())
        }
        [flag] if flag == "--prefix" => outln!("{}", crate::PREFIX),
        #[cfg(debug_assertions)]
        [command, names @ ..] if command == "plan" && !names.is_empty() => {
            crate::cancel::install()?;
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?;
            let mut catalog = Catalog::new()?;
            let temp = tempfile::tempdir()?;
            let output = temp.path().join("plan");
            let mut formulas = crate::tap::homebrew::Jobs::default();
            for name in names.iter().filter(|n| crate::tap::homebrew::qualified(n).is_some()) {
                formulas.start(&output, name)?;
            }
            formulas.reserve_dependencies(&output)?;
            runtime.block_on(formulas.resolve(&mut catalog))?;
            let rows = runtime.block_on(catalog.resolve(names))?.into_iter().map(|package| {
                use crate::catalog::PackageSource;
                let (version, source) = match package.source {
                    PackageSource::Formula(_) => (package.formula.effective_version(), "third-party formula"),
                    PackageSource::Isotope => ("version selected by IrnBru".to_owned(), "IrnBru Isotope"),
                    PackageSource::Cask(_) => (package.formula.effective_version(), "homebrew/cask"),
                    PackageSource::Homebrew if package.formula.name == "mise" => (crate::mise::VERSION.to_owned(), "jdx/mise"),
                    PackageSource::Homebrew => (package.formula.effective_version(), "homebrew/core"),
                };
                let name = package.formula.name;
                (crate::tap::homebrew::qualified(&name).unwrap_or(name), version, source.to_owned())
            }).collect::<Vec<_>>();
            write_columns(&rows, &mut std::io::stdout().lock())?;
            outln!("Plan only; installation will resolve and review a fresh concrete candidate.");
        }
        [command] if command == "--check-homebrew-updates" || command == "outdated" => {
            let inventory = request("bottles", "")?;
            let runtime = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()?;
            let mut result = runtime.block_on(async {
                tokio::time::timeout(std::time::Duration::from_secs(60), check_updates(inventory))
                    .await
            })??;
            if command == "outdated" {
                let mut failures = Vec::new();
                let managed = managed_updates(&mut failures);
                append_managed_updates(&mut result, &managed)?;
                if let Err(error) = write_outdated(&result, &mut std::io::stdout().lock()) {
                    failures.push(error.to_string());
                }
                if !failures.is_empty() { return Err(failures.join("\n").into()); }
            } else {
                outln!("{}", serde_json::to_string(&result)?);
            }
        }
        [tap,preview,name,formula,archive,destination] if tap=="tap" && preview=="preview" => {
            crate::tap::homebrew::preview(name,formula.as_ref(),archive.as_ref(),destination.as_ref())?;
        }
        [command] if command == "list" => status()?,
        [command, flag] if command == "list" && flag == "--all" => status()?,
        [command, names @ ..] if matches!(command.as_str(), "list" | "--prefix") && !names.is_empty() => {
            if command == "--prefix" && names.len() != 1 { return Err("--prefix accepts one formula".into()); }
            let prefix = std::path::Path::new(crate::PREFIX);
            for name in installed_names(names)? {
                let opt = prefix.join("opt").join(&name);
                let directory = if opt.is_dir() {
                    if command == "--prefix" { outln!("{}", opt.display()); continue; }
                    opt.canonicalize()?
                } else {
                    let tool = managed_tool(&name).ok_or_else(|| format!("{name} is not installed"))?;
                    let command_path = prefix.join("bin").join(tool);
                    let target = std::fs::read_link(&command_path).map_err(|_| format!("{name} is not installed"))?;
                    let rack = prefix.join("pkg").join(if tool == "aws" { "awscli" } else { tool });
                    let executable = command_path.parent().unwrap().join(target).canonicalize()?;
                    let generation = executable.strip_prefix(&rack)?.components().next().ok_or("invalid managed generation")?;
                    rack.join(generation)
                };
                if command == "--prefix" { outln!("{}", directory.display()); continue; }
                use std::io::Write;
                let mut output = std::io::stdout().lock();
                for entry in walkdir::WalkDir::new(directory).sort_by_file_name() {
                    let entry = entry?;
                    if !entry.file_type().is_dir()
                        && let Err(error) = writeln!(output, "{}", entry.path().display()) {
                        if error.kind() == std::io::ErrorKind::BrokenPipe { return Ok(()); }
                        return Err(error.into());
                    }
                }
            }
        }
        [command, names @ ..] if command == "install" && !names.is_empty() => {
            install_batch(names, resolve_tap_redirect, |batch| {
                let reply = request("bottle-install", batch)?;
                outln!("{}", reply["result"].as_str().ok_or("invalid install response")?);
                Ok(())
            })?;
        }
        [command, names @ ..] if command == "cleanup" => {
            let names = installed_names(names)?;
            if names.len() > 32 || names.iter().any(|n| n == "bru") {
                return Err("select up to 32 installed formulae or casks".into());
            }
            for name in &names { policy::core_name(name)?; }
            eprintln!("irnbru: Checking for inactive versions…");
            let reply = request("cleanup", &names.join("\n"))?;
            outln!("{}", reply["result"].as_str().ok_or("invalid cleanup response")?);
        }
        [command, names @ ..] if command == "uninstall" && !names.is_empty() => {
            let names = installed_names(names)?;
            if names.len() > 32 {
                return Err("select at most 32 packages".into());
            }
            for name in &names { policy::core_name(name)?; }
            if names.iter().any(|n| n == "bru") {
                return Err("removing bru itself is not supported".into());
            }
            eprintln!("irnbru: Preparing uninstall of {}…", names.join(", "));
            let reply = request("uninstall", &names.join("\n"))?;
            outln!(
                "{}",
                reply["result"]
                    .as_str()
                    .ok_or("invalid uninstall response")?
            );
        }
        [command] if command == "upgrade" => {
            eprintln!("irnbru: Checking for outdated packages…");
            let inventory = request("bottles", "")?;
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
            let updates = runtime.block_on(async {
                tokio::time::timeout(std::time::Duration::from_secs(60), check_updates(inventory)).await
            })??;
            let mut failures = Vec::new();
            if let Err(error) = write_outdated(&updates, &mut std::io::sink()) { failures.push(error.to_string()); }
            let managed = managed_updates(&mut failures);
            let targets = upgrade_targets(&updates, &managed, unsafe { bru_defer_major_upgrades() })?;
            if !failures.is_empty() { eprintln!("Some updates could not be checked:\n{}", failures.join("\n")); }
            if !targets.is_empty() || failures.is_empty() { upgrade_targets_using(&targets, upgrade)?; }
            if !failures.is_empty() { return Err("Upgrade checks were incomplete.".into()); }
        }
        [command, names @ ..] if command == "upgrade" && !names.is_empty() => {
            let names = installed_names(names)?;
            for name in &names {
                policy::core_name(name)?;
                if name == "bru" {
                    return Err("use the tool's reviewed update controls in IrnBru".into());
                }
            }
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
            runtime.block_on(upgrade_named(
                Path::new(crate::PREFIX), &names, &Catalog::new()?, upgrade, &mut std::io::stdout(),
            ))?;
        }
        _ => return Err("unsupported command; use bru --help for available commands.".into()),
    }
    Ok(())
}

// Resolve CLI spellings before submitting one request. A failed redirect
// cannot silently substitute a different tap or prevent unrelated installs.
fn install_batch(names: &[String], redirect: impl Fn(&str) -> Result<String>, install: impl FnOnce(&str) -> Result<()>) -> Result<()> {
    let opt = Path::new(crate::PREFIX).join("opt");
    let mut failures = Vec::new();
    let mut candidates = Vec::new();
    for requested in names {
        let name = requested.strip_prefix("homebrew/core/").unwrap_or(requested);
        let resolved = tap_argument(name, true, &opt, &redirect).and_then(|store| {
            let name = store.unwrap_or_else(|| name.to_owned());
            policy::core_name(&name)?;
            Ok(name)
        });
        match resolved {
            Ok(name) => candidates.push(name),
            Err(error) if names.len() > 1 => failures.push(format!("Skipped {requested} — {error}")),
            Err(error) => return Err(error),
        }
    }
    if !candidates.is_empty() {
        let names = install_names::resolve(&candidates)?;
        eprintln!("irnbru: Preparing installation of {}…", names.join(", "));
        if let Err(error) = install(&names.join("\n")) {
            for failure in failures { eprintln!("{failure}"); }
            return Err(error);
        }
    }
    if failures.is_empty() { Ok(()) } else { Err(failures.join("\n").into()) }
}

fn resolve_tap_redirect(name: &str) -> Result<String> {
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    let (target, _) = runtime.block_on(crate::tap::redirect::resolve(&Catalog::new()?, name, None))?;
    if target != name {
        eprintln!("{name} → {target}");
    }
    Ok(target)
}

fn tap_argument(
    name: &str,
    installing: bool,
    opt: &Path,
    redirect: impl FnOnce(&str) -> Result<String>,
) -> Result<Option<String>> {
    use crate::tap::{canonical_qualified, homebrew};
    let decoded = homebrew::qualified(name);
    let qualified = decoded.as_deref().unwrap_or(name);
    let Some(store) = homebrew::store_name(qualified) else {
        return Ok(None);
    };
    // A listed package must remain addressable by its installed name after a rename.
    if !installing && opt.join(&store).is_dir() {
        return Ok(Some(store));
    }
    if let Some(core) = qualified.strip_prefix("homebrew/core/") {
        return Ok(Some(core.to_owned()));
    }
    let isotope = |name: &str| match name {
        "posthog/tap/hog" => Some("hog"),
        "supabase/tap/supabase" => Some("supabase"),
        _ => None,
    };
    if let Some(tool) = isotope(qualified) {
        return Ok(Some(tool.to_owned()));
    }
    let target = if installing {
        redirect(qualified)?
    } else {
        canonical_qualified(qualified).to_owned()
    };
    let target = if let Some(tool) = isotope(&target) {
        tool.to_owned()
    } else {
        homebrew::store_name(&target).unwrap_or(target)
    };
    Ok(Some(target))
}

fn installed_names(names: &[String]) -> Result<Vec<String>> {
    let opt = std::path::Path::new(crate::PREFIX).join("opt");
    let mut resolved = Vec::new();
    for name in names {
        policy::core_name(name)?;
        let canonical = if opt.join(name).is_dir() { name.clone() }
            else if let Some(tool) = managed_tool(name) { managed_package_name(tool).to_owned() }
            else { install_names::resolve(std::slice::from_ref(name))?.remove(0) };
        if !resolved.contains(&canonical) { resolved.push(canonical); }
    }
    Ok(resolved)
}

fn managed_tool(name: &str) -> Option<&str> {
    Some(match name {
        "firebase-cli" | "firebase-tools" => "firebase",
        "vercel-cli" => "vercel",
        "azure-cli" => "az",
        "cloudflare-cli" | "cloudflare" => "cf",
        "flyctl" => "fly",
        "aws" | "awscli" | "awscli@2" => "aws",
        "gcloud-cli" | "google-cloud-sdk" => "gcloud",
        "gh" | "gcloud" | "az" | "doctl" | "vercel" | "firebase" | "hog" | "supabase" | "railway" | "keyring" => name,
        _ => return None,
    })
}

fn managed_package_name(tool: &str) -> &str {
    match tool {
        "aws" => "awscli",
        "az" => "azure-cli",
        "cf" => "cloudflare-cli",
        "firebase" => "firebase-cli",
        "fly" => "flyctl",
        "gcloud" => "gcloud-cli",
        _ => tool,
    }
}

const MANAGED_TOOLS: [&str; 13] = ["gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"];

async fn upgrade_named(
    prefix: &Path,
    names: &[String],
    catalog: &Catalog,
    perform: impl FnMut(&str, &str) -> Result<Value>,
    output: &mut impl std::io::Write,
) -> Result<()> {
    let mut targets = Vec::new();
    for name in names {
        let active = prefix.join("opt").join(name);
        let managed = managed_tool(name).filter(|_| !active.is_dir());
        // Only a confirmed match can bypass the normal preparation and approval path.
        if managed.is_none()
            && let Some((installed, scheme)) = inventory::core_version(prefix, name)
            && let Ok((latest, metadata)) = core_update(catalog, name).await
            && formula_status(&installed, scheme, &latest, &metadata) == "current"
            && std::fs::read_link(&active).ok().as_deref()
                == Some(Path::new("../pkg").join(name).join(&installed).as_path())
        {
            display_result(writeln!(output, "{name} {installed} is already current."))?;
            continue;
        }
        crate::cancel::check()?;
        targets.push(match managed {
            Some(tool) => ("managed-upgrade".into(), tool.to_owned()),
            None => ("bottle-upgrade".into(), name.clone()),
        });
    }
    if !targets.is_empty() { submit_upgrades(&targets, perform, output)?; }
    Ok(())
}

fn managed_updates(failures: &mut Vec<String>) -> Vec<Value> {
    MANAGED_TOOLS.into_iter().map(|tool| {
        match request("managed-state", tool) {
            Ok(snapshot) => {
                if let Some(error) = snapshot["installation"]["discoveryError"].as_str() {
                    failures.push(format!("{tool}: {error}"));
                }
                snapshot
            }
            Err(error) => {
                failures.push(format!("{tool}: {error}"));
                serde_json::json!({"installation":{"installed":null}})
            }
        }
    }).collect()
}

fn managed_display_version(version: &str) -> String {
    version.replace("-irnbru.", "+bru.")
}

fn append_managed_updates(result: &mut Value, managed: &[Value]) -> Result<()> {
    let rows = result["packages"].as_array_mut().ok_or("invalid update results")?;
    for (tool, snapshot) in MANAGED_TOOLS.into_iter().zip(managed) {
        let state = &snapshot["installation"];
        if snapshot["updateAvailable"] == true && !state["installed"].is_null() {
            rows.push(serde_json::json!({
                "name": managed_package_name(tool), "status": "available",
                "installed": state["installed"]["version"].as_str().map(managed_display_version),
                "latest": state["candidate"]["version"].as_str().map(managed_display_version)
            }));
        }
    }
    Ok(())
}

fn upgrade_targets(updates: &Value, managed: &[Value], defer_majors: bool) -> Result<Vec<(String, String)>> {
    let mut targets = Vec::new();
    for package in updates["packages"].as_array().ok_or("invalid update results")? {
        if package["status"] == "available" && !(defer_majors && deferred(package["majorUpgradeDeadline"].as_f64())) {
            let name = package["name"].as_str().ok_or("invalid package name")?;
            policy::core_name(name)?;
            targets.push(("bottle-upgrade".into(), name.into()));
        }
    }
    for (tool, snapshot) in MANAGED_TOOLS.into_iter().zip(managed) {
        let state = snapshot["installation"].as_object().ok_or("invalid managed package state")?;
        let installed = state.get("installed");
        if let Some(installed) = installed.filter(|value| !value.is_null()) {
            let old = installed["digest"].as_str().ok_or("invalid installed digest")?;
            let new = state.get("candidate").and_then(|value| value["digest"].as_str()).ok_or("invalid candidate digest")?;
            let update_available = snapshot["updateAvailable"].as_bool().unwrap_or(old != new);
            if update_available && !(defer_majors && deferred(snapshot["majorUpgradeDeadline"].as_f64())) {
                targets.push(("managed-upgrade".into(), tool.into()));
            }
        }
    }
    Ok(targets)
}

fn deferred(deadline: Option<f64>) -> bool {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    deadline.is_some_and(|date| date > now.as_secs_f64())
}

fn upgrade_targets_using(targets: &[(String, String)], perform: impl FnMut(&str, &str) -> Result<Value>) -> Result<()> {
    if targets.is_empty() {
        outln!("No packages are eligible for Upgrade All.");
        return Ok(());
    }
    submit_upgrades(targets, perform, &mut std::io::stdout())
}

fn submit_upgrades(targets: &[(String, String)], mut perform: impl FnMut(&str, &str) -> Result<Value>,
                   output: &mut impl std::io::Write) -> Result<()> {
    crate::cancel::check()?;
    let reply = if let [(operation, name)] = targets {
        let package = if operation == "managed-upgrade" { managed_package_name(name) } else { name };
        eprintln!("irnbru: Preparing upgrade for {package}…");
        perform(operation, name)?
    } else {
        let mut bottles = Vec::new();
        let mut tools = Vec::new();
        for (operation, name) in targets {
            if operation == "managed-upgrade" { tools.push(name); } else { bottles.push(name); }
        }
        eprintln!("irnbru: Preparing upgrades for {} packages…", targets.len());
        perform("batch-upgrade", &serde_json::json!({"bottles": bottles, "tools": tools}).to_string())?
    };
    display_result(writeln!(output, "{}", reply["result"].as_str().ok_or("invalid upgrade response")?))?;
    Ok(())
}

fn status() -> Result<()> {
    let rows = inventory::rows(std::path::Path::new(crate::PREFIX))?;
    write_columns(&rows, &mut std::io::stdout().lock())
}

fn help() -> Result<()> {
    outln!(
        "bru: Homebrew, rebuilt for agents

  install FORMULA...     Review installation
  upgrade [FORMULA...]   Upgrade named packages or all outdated packages
    --allow-running      Allow replacement of a running package
  cleanup [FORMULA...]   Review and remove unused versions of installed packages
  uninstall FORMULA...   Remove installed package files and links
  outdated               List outdated Homebrew packages and Isotopes
  list [FORMULA...]      List installed packages or files in a formula
  services [COMMAND]     List and control formula services
  doctor                 Check helper setup, command paths and Git signing

Blessed Scripts
  bless [-e] PATH        Review a script
  run PATH [ARGS...]     Run a reviewed Blessed Script
  secret NAME            Read a named secret from an authorized Blessed Script
  unbless PATH           Revoke a Blessed Script

modes
  --prefix [FORMULA]   Print installation or formula prefix
  --version, -v        Print version
  --help, -h           Show this help
  --brew               `brew` compatibility"
    );
    #[cfg(debug_assertions)]
    outln!("\nDebug only: plan FORMULA... (p) previews dependency resolution.");
    Ok(())
}

fn write_columns(rows: &[(String, String, String)], output: &mut impl std::io::Write) -> Result<()> {
    let name_width = rows.iter().map(|(name, _, _)| name.chars().count()).max().unwrap_or(0);
    let version_width = rows.iter().map(|(_, version, _)| version.chars().count()).max().unwrap_or(0);
    for (name, installed, latest) in rows {
        display_result(writeln!(output, "{name:<name_width$}  {installed:<version_width$}  {latest}"))?;
    }
    Ok(())
}

fn write_outdated(result: &Value, output: &mut impl std::io::Write) -> Result<()> {
    let mut errors = Vec::new();
    let mut rows = Vec::new();
    for package in result["packages"].as_array().ok_or("invalid update results")? {
        let name = package["name"].as_str().ok_or("invalid package name")?;
        let qualified = crate::tap::homebrew::qualified(name);
        let name = qualified.as_deref().unwrap_or(name);
        match package["status"].as_str() {
            Some("available") => rows.push((name.to_owned(),
                package["installed"].as_str().ok_or("invalid installed version")?.to_owned(),
                package["latest"].as_str().ok_or("invalid latest version")?.to_owned())),
            Some("current" | "ahead" | "disabled") => {}
            Some("failed") => errors.push(format!("{name}: {}",
                package["error"].as_str().unwrap_or("update check failed"))),
            Some("different") => errors.push(format!("{name}: version scheme changed; cannot determine whether an update is available")),
            _ => return Err("invalid update status".into()),
        }
    }
    write_columns(&rows, output)?;
    if !errors.is_empty() {
        return Err(errors.join("\n").into());
    }
    Ok(())
}

fn license_text(value: &Value) -> Option<String> {
    if let Some(text) = value.as_str() { return Some(text.to_owned()); }
    for (key, separator) in [("any_of", " OR "), ("all_of", " AND ")] {
        if let Some(licenses) = value[key].as_array() {
            let parts = licenses.iter().map(license_text).collect::<Option<Vec<_>>>()?;
            return Some(format!("({})", parts.join(separator)));
        }
    }
    if value.is_null() { None } else { Some(value.to_string()) }
}

// Read-only catalog information; never passed to the publication backend as authority.
async fn check_updates(inventory: Value) -> Result<Value> {
    check_updates_using(inventory, Catalog::new()?).await
}

async fn check_updates_using(inventory: Value, catalog: Catalog) -> Result<Value> {
    use futures::{StreamExt, stream};
    let packages = inventory["packages"]
        .as_array()
        .ok_or("invalid package inventory")?;
    const UPDATE_CONCURRENCY: usize = 50;
    let tap_repos = packages.iter().filter_map(|p| {
        let name = crate::tap::homebrew::qualified(p["name"].as_str()?)?;
        let mut parts = name.split('/');
        Some(format!("{}/homebrew-{}", parts.next()?, parts.next()?))
    }).collect::<std::collections::BTreeSet<_>>();
    let heads = stream::iter(tap_repos.into_iter().map(|repo| {
        let catalog = &catalog;
        async move { let head = catalog.tap_head(&repo).await; (repo, head) }
    })).buffer_unordered(UPDATE_CONCURRENCY).collect::<std::collections::BTreeMap<_, _>>().await;
    let mut results = stream::iter(packages.iter().filter(|p| p["source"] != "npm" && p["source"] != "rustup" && p["source"] != "go" && p["source"] != "cargo" && p["source"] != "uv").map(|package| {
        let catalog = &catalog;
        let heads = &heads;
        async move {
            let name = package["name"].as_str().ok_or("invalid package name")?;
            policy::core_name(name)?;
            let installed = package["version"].as_str().ok_or("invalid installed version")?;
            let is_cask = package["source"] == "homebrew/cask";
            let tap = crate::tap::homebrew::qualified(name);
            let latest = if let Some(qualified) = &tap {
                let parts = qualified.split('/').collect::<Vec<_>>();
                match &heads[&format!("{}/homebrew-{}", parts[0], parts[1])] {
                    Err(error) => Err(error.clone()),
                    Ok((_, rev)) if package["tapRevision"].as_str() == Some(rev.as_str()) =>
                        Ok((installed.to_owned(), serde_json::json!({"desc":package["tapDescription"]}))),
                    Ok((repo, rev)) => crate::tap::homebrew::update_metadata(catalog, name, repo, rev).await.map_err(|e| e.to_string()),
                }
            } else if is_cask {
                catalog.cask_for_update(name).await
            } else {
                core_update(catalog, name).await
            };
            let result = match latest {
                Ok((version, metadata)) => {
                    let scheme = package["versionScheme"].as_str().and_then(|s| s.parse().ok());
                    let state = formula_status(installed, scheme, &version, &metadata);
                    let major = unsafe { bru_initial_major(CString::new(installed)?.as_ptr(), CString::new(version.as_str())?.as_ptr()) };
                    let deadline = if state == "available" && major >= 0 {
                        let upstream = version.split('_').next().unwrap_or(&version);
                        let date = if is_cask || tap.is_some() { None } else { catalog.version_date(name, upstream).await };
                        let timestamp = date
                            .and_then(|date| CString::new(date).ok()).unwrap_or_default();
                        Some(unsafe { bru_major_upgrade_deadline(CString::new(name)?.as_ptr(), major, timestamp.as_ptr()) })
                    } else { None };
                    serde_json::json!({"name":name,"installed":installed,"latest":version,"status":state,"majorUpgradeDeadline":deadline,
                        "description":metadata["desc"].as_str(),
                        "license":license_text(&metadata["license"])})
                }
                Err(error) => serde_json::json!({"name":name,"installed":installed,"status":"failed","error":error}),
            };
            Ok::<Value, Box<dyn std::error::Error>>(result)
        }
    })).buffer_unordered(UPDATE_CONCURRENCY).collect::<Vec<_>>().await.into_iter().collect::<Result<Vec<_>>>()?;
    results.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    Ok(serde_json::json!({"packages":results}))
}

async fn core_update(catalog: &Catalog, name: &str) -> std::result::Result<(String, Value), String> {
    if name == "uv" {
        return Ok((crate::uv::VERSION.to_owned(), serde_json::json!({"desc":"Signed Astral Python package manager","license":"MIT OR Apache-2.0"})));
    }
    let package = catalog.fetch_for_update(name).await?;
    let metadata = package.metadata;
    if metadata.get("version_scheme").is_some_and(|v| !v.is_u64())
        || metadata.get("disabled").is_some_and(|v| !v.is_boolean())
    {
        return Err("invalid Homebrew version or availability metadata".into());
    }
    Ok((package.formula.effective_version(), metadata))
}

fn formula_status(installed: &str, scheme: Option<u64>, latest: &str, metadata: &Value) -> &'static str {
    update_status(installed, latest, scheme, metadata["version_scheme"].as_u64().unwrap_or(0),
        metadata["disabled"].as_bool().unwrap_or(false))
}

fn update_status(installed: &str, latest: &str, installed_scheme: Option<u64>, scheme: u64, disabled: bool) -> &'static str {
    if disabled {
        return "disabled";
    }
    let order = installed_scheme.map(|old| scheme.cmp(&old)).unwrap_or(std::cmp::Ordering::Equal)
        .then_with(|| crate::version::compare_packages(latest, installed));
    if order.is_eq() {
        return "current";
    }
    // Existing protected receipts don't record version_scheme. Do not infer
    // ordering across a changed scheme from the version text alone.
    if installed_scheme.is_none() && scheme != 0 && order.is_lt() {
        return "different";
    }
    if order.is_gt() { "available" } else { "ahead" }
}

#[cfg(test)]
mod update_tests {
    #[test]
    fn one_install_request_includes_core_and_surviving_taps() {
        let names = ["jq", "one/tools/widget", "homebrew/core/tree", "two/tools/widget"].map(String::from);
        let error = super::install_batch(&names, |name| {
            if name.starts_with("one/") { return Err("unavailable".into()); }
            Ok(name.into())
        }, |batch| {
            assert_eq!(batch, "jq\ntree\nformula.two.tools.widget");
            Ok(())
        }).unwrap_err();
        assert_eq!(error.to_string(), "Skipped one/tools/widget — unavailable");
        let error = super::install_batch(&names, |name| Ok(name.into()), |batch| {
            assert_eq!(batch, "jq\nformula.one.tools.widget\ntree\nformula.two.tools.widget");
            Err("Installation canceled.".into())
        }).unwrap_err();
        assert_eq!(error.to_string(), "Installation canceled.");
    }

    #[test]
    fn both_tap_spellings_share_the_install_redirect_and_installed_lookup() {
        let opt = tempfile::tempdir().unwrap();
        let old = "formula.steipete.tap.gogcli";
        let current = "formula.openclaw.tap.gogcli";
        for name in ["steipete/tap/gogcli", old] {
            let redirect = |qualified: &str| {
                assert_eq!(qualified, "steipete/tap/gogcli");
                Ok("openclaw/tap/gogcli".to_owned())
            };
            assert_eq!(tap_argument(name, true, opt.path(), redirect).unwrap().as_deref(), Some(current));
            assert_eq!(tap_argument(name, false, opt.path(), |_| unreachable!()).unwrap().as_deref(), Some(current));
        }

        std::fs::create_dir(opt.path().join(old)).unwrap();
        for name in ["steipete/tap/gogcli", old] {
            assert_eq!(tap_argument(name, false, opt.path(), |_| unreachable!()).unwrap().as_deref(), Some(old));
        }
        for name in ["posthog/tap/hog", "formula.posthog.tap.hog"] {
            assert_eq!(tap_argument(name, true, opt.path(), |_| unreachable!()).unwrap().as_deref(), Some("hog"));
        }
        for name in ["supabase/tap/supabase", "formula.supabase.tap.supabase"] {
            assert_eq!(tap_argument(name, true, opt.path(), |_| unreachable!()).unwrap().as_deref(), Some("supabase"));
        }
    }

    #[test]
    fn licenses_preserve_compound_expressions() {
        assert_eq!(super::license_text(&serde_json::json!({"any_of":["MIT", {"all_of":["BSD-2-Clause", "Apache-2.0"]}]})),
            Some("(MIT OR (BSD-2-Clause AND Apache-2.0))".to_owned()));
        assert_eq!(super::license_text(&serde_json::Value::Null), None);
    }
    use super::*;
    #[test]
    fn outdated_includes_installed_isotope_revisions() {
        let mut result = serde_json::json!({"packages":[]});
        let managed = [serde_json::json!({"updateAvailable":true, "installation":{
            "installed":{"version":"v2.103.3-irnbru.5"}, "candidate":{"version":"v2.103.3+bru.6"}}})];
        super::append_managed_updates(&mut result, &managed).unwrap();
        let mut out = Vec::new();
        super::write_outdated(&result, &mut out).unwrap();
        let text = String::from_utf8(out).unwrap();
        assert!(text.contains("gh") && text.contains("v2.103.3+bru.5") && text.contains("v2.103.3+bru.6"));
    }

    #[test]
    fn upgrade_all_includes_dependencies_and_managed_rebuilds() {
        let updates = serde_json::json!({"packages":[
            {"name":"dep","installed":"1","latest":"2","status":"available"},
            {"name":"current","status":"current"}]});
        let managed = [serde_json::json!({"installation":{"installed":{"digest":"old"},"candidate":{"digest":"new"}}}), serde_json::json!({"installation":{"installed":null}})];
        let targets = upgrade_targets(&updates, &managed, true).unwrap();
        assert_eq!(targets, vec![("bottle-upgrade".into(), "dep".into()), ("managed-upgrade".into(), "gh".into())]);
        let mut calls = Vec::new();
        assert!(upgrade_targets_using(&targets, |_, name| { calls.push(name.to_owned()); Err("Canceled".into()) }).is_err());
        assert_eq!(calls.len(), 1);
        assert_eq!(serde_json::from_str::<Value>(&calls[0]).unwrap(), serde_json::json!({"bottles":["dep"],"tools":["gh"]}));
        assert_eq!(upgrade_targets(&serde_json::json!({"packages":[{"name":"bad","status":"failed","error":"offline"}]}), &managed, true).unwrap(), targets[1..]);
        let current = serde_json::json!({"installation":{"installed":{"digest":"same"},"candidate":{"digest":"same"}}});
        assert!(upgrade_targets(&serde_json::json!({"packages":[]}), &[current.clone(), current], true).unwrap().is_empty());
        let aws = serde_json::json!({"updateAvailable":false,"installation":{
            "installed":{"digest":"old","version":"2.43.6"},"candidate":{"digest":"new","version":"2.43.6"}}});
        assert_eq!(upgrade_targets(&updates, &[managed[0].clone(), aws], true).unwrap(), targets);
    }

    #[test]
    fn upgrade_all_respects_bottle_and_managed_deadlines() {
        let future = 4102444800_u64;
        let updates = serde_json::json!({"packages":[{"name":"dep","installed":"1","latest":"2",
            "status":"available","majorUpgradeDeadline":future}]});
        let managed = [serde_json::json!({"installation":{"installed":{"digest":"old"},"candidate":{"digest":"new"}},
            "majorUpgradeDeadline":future}), serde_json::json!({"installation":{"installed":null}})];
        assert!(upgrade_targets(&updates, &managed, true).unwrap().is_empty());
        assert_eq!(upgrade_targets(&updates, &managed, false).unwrap().len(), 2);
    }

    #[test]
    fn helper_setup_is_only_offered_for_foreground_transport_failures() {
        for message in ["Installer unavailable.", "Installer disconnected; installation review canceled. Reopen IrnBru and refresh Packages before retrying.", "Cannot connect to the IrnBru installer. XPC error", "Package service unavailable. Open the current IrnBru app."] {
            assert!(helper_setup_needed(message, false));
            assert!(!helper_setup_needed(message, true));
        }
        for message in ["Installation canceled.", "node is running", "Bottle preparation failed", "Installation request timed out. Refresh Packages before retrying; publication may have completed."] {
            assert!(!helper_setup_needed(message, false));
        }
    }

    #[test]
    fn package_tables_align_bottles_and_isotopes_together() {
        let rows = vec![
            ("libffi".into(), "3.8.0".into(), "/opt/bru/pkg/libffi".into()),
            ("gh".into(), "v2.103.3".into(), "/opt/bru/bin/gh".into()),
        ];
        let mut output = Vec::new();
        write_columns(&rows, &mut output).unwrap();
        assert_eq!(String::from_utf8(output).unwrap(),
            "libffi  3.8.0     /opt/bru/pkg/libffi\ngh      v2.103.3  /opt/bru/bin/gh\n");
    }

    #[test]
    fn outdated_output_lists_updates_and_reports_incomplete_checks() {
        let mut output = Vec::new();
        let result = serde_json::json!({"packages":[
            {"name":"formula.owner.tap.tool","installed":"1.0","latest":"2.0","status":"available"},
            {"name":"jq","status":"current"},
            {"name":"broken","status":"failed","error":"HTTP 503"}
        ]});
        let error = write_outdated(&result, &mut output).unwrap_err();
        assert_eq!(String::from_utf8(output).unwrap(), "owner/tap/tool  1.0  2.0\n");
        assert!(error.to_string().contains("broken: HTTP 503"));
        let mut output = Vec::new();
        write_outdated(&serde_json::json!({"packages":[{"name":"jq","status":"current"}]}), &mut output).unwrap();
        assert!(output.is_empty());
    }

    #[test]
    fn outdated_columns_align_across_different_lengths() {
        let result = serde_json::json!({"packages":[
            {"name":"libffi","installed":"3.8.0","latest":"3.8.1","status":"available"},
            {"name":"node","installed":"26.13.0_2","latest":"26.13.1","status":"available"}
        ]});
        let mut output = Vec::new();
        write_outdated(&result, &mut output).unwrap();
        assert_eq!(String::from_utf8(output).unwrap(),
            "libffi  3.8.0      3.8.1\nnode    26.13.0_2  26.13.1\n");
    }

    #[tokio::test]
    async fn named_upgrade_only_prepares_unconfirmed_or_outdated_formulae() {
        use serde_json::json;
        use std::{fs, os::unix::fs::symlink};
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};

        let root = tempfile::tempdir().unwrap();
        let prefix = root.path();
        fs::create_dir(prefix.join("opt")).unwrap();
        let server = MockServer::start().await;
        for name in ["same", "rebuilt", "revision", "newer", "scheme", "offline", "malformed", "disabled", "unrelated", "cask"] {
            let dir = prefix.join("pkg").join(name).join("2.0");
            fs::create_dir_all(&dir).unwrap();
            symlink(format!("../pkg/{name}/2.0"), prefix.join("opt").join(name)).unwrap();
            let identity = json!({
                "name": name, "version": "2.0", "version_scheme": 0,
                "recipe": if name == "cask" { "binary-cask-v1" } else { "full-bottle-v7" },
            });
            fs::write(dir.join(".irnbru-receipt.json"), json!({"identity":identity.to_string()}).to_string()).unwrap();
            if matches!(name, "unrelated" | "cask") { continue; }
            let response = if name == "offline" {
                ResponseTemplate::new(503)
            } else {
                ResponseTemplate::new(200).set_body_json(json!({
                    "name":name, "tap":"homebrew/core", "dependencies":["unrelated"],
                    "versions":{"stable": if name == "newer" { "2.1" } else { "2.0" }},
                    "revision":u32::from(name == "revision"),
                    "version_scheme": if name == "malformed" { json!("bad") } else { json!(u64::from(name == "scheme")) },
                    "disabled":name == "disabled",
                    "bottle":{"stable":{"files":{}, "rebuild":u32::from(name == "rebuilt")}}
                }))
            };
            Mock::given(path(format!("/{name}.json"))).respond_with(response).expect(1).mount(&server).await;
        }

        let names = ["same", "revision", "rebuilt", "newer", "scheme", "offline", "malformed", "disabled", "cask", "gh"].map(String::from);
        let mut calls = Vec::new();
        let mut output = Vec::new();
        upgrade_named(prefix, &names, &Catalog::for_update_test(server.uri()), |operation, name| {
            assert_eq!(operation, "batch-upgrade");
            calls.push(serde_json::from_str::<Value>(name).unwrap());
            Ok(json!({"result":"8 upgraded"}))
        }, &mut output).await.unwrap();

        assert_eq!(server.received_requests().await.unwrap().len(), 8);
        assert_eq!(calls, [json!({
            "bottles":["revision","newer","scheme","offline","malformed","disabled","cask"], "tools":["gh"]
        })]);
        assert_eq!(String::from_utf8(output).unwrap(),
            "same 2.0 is already current.\nrebuilt 2.0 is already current.\n8 upgraded\n");
    }

    #[tokio::test]
    async fn checks_every_formula_in_a_large_inventory() {
        use wiremock::{Mock, MockServer, Request, ResponseTemplate, matchers::method};
        let server = MockServer::start().await;
        Mock::given(method("GET")).respond_with(|request: &Request| {
            let name = request.url.path().trim_start_matches('/').strip_suffix(".json").unwrap();
            ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "name": name, "tap": "homebrew/core", "versions": {"stable": "1.0"},
                "dependencies": [], "bottle": {"stable": {"files": {}}}
            }))
        }).expect(513).mount(&server).await;
        let packages: Vec<_> = (0..513).map(|i| {
            serde_json::json!({"name": format!("pkg-{i:03}"), "version": "1.0"})
        }).collect();
        let result = check_updates_using(serde_json::json!({"packages": packages}), Catalog::for_update_test(server.uri())).await.unwrap();
        let rows = result["packages"].as_array().unwrap();
        assert_eq!(rows.len(), packages.len());
        for (row, package) in rows.iter().zip(&packages) {
            assert_eq!(row["name"], package["name"]);
            assert_eq!(row["status"], "current");
        }
    }

    #[tokio::test]
    async fn failed_formula_does_not_hide_successful_checks() {
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};
        let server = MockServer::start().await;
        Mock::given(path("/good.json")).respond_with(ResponseTemplate::new(200).set_body_json(
            serde_json::json!({"name":"good","desc":"A useful tool","license":"MIT","tap":"homebrew/core","versions":{"stable":"2.0"},"revision":1,"dependencies":[],"bottle":{"stable":{"files":{}}}})
        )).mount(&server).await;
        Mock::given(path("/brew/good.json")).respond_with(ResponseTemplate::new(200).set_body_json(
            serde_json::json!({"data":{"versionFreshness":{"packageManager":{"version":"2.0","updatedAt":"2020-01-01T00:00:00Z"}}}})
        )).mount(&server).await;
        Mock::given(path("/broken.json"))
            .respond_with(ResponseTemplate::new(503))
            .mount(&server)
            .await;
        let inventory = serde_json::json!({"packages":[{"name":"good","version":"1.0"},{"name":"broken","version":"1.0"}]});
        let result = check_updates_using(inventory, Catalog::for_update_test(server.uri()))
            .await
            .unwrap();
        assert_eq!(result["packages"][0]["status"], "failed");
        assert_eq!(result["packages"][1]["status"], "available");
        assert_eq!(result["packages"][1]["latest"], "2.0_1");
        assert_eq!(result["packages"][1]["description"], "A useful tool");
        assert_eq!(result["packages"][1]["license"], "MIT");
        assert_eq!(result["packages"][1]["majorUpgradeDeadline"], 1579046400.0);
        assert_eq!(server.received_requests().await.unwrap().len(), 3);
    }
    #[test]
    fn update_checks_handle_revisions_prereleases_and_unknown_schemes() {
        assert_eq!(update_status("1.0_9", "1.0_10", None, 0, false), "available");
        assert_eq!(update_status("1.0_10", "1.0_9", None, 0, false), "ahead");
        assert_eq!(update_status("1.0rc1", "1.0", None, 0, false), "available");
        assert_eq!(update_status("1.0", "1.0rc1", None, 0, false), "ahead");
        assert_eq!(update_status("1.0", "1.0_0", None, 0, false), "current");
        assert_eq!(update_status("2025", "1.0", Some(0), 1, false), "available");
        assert_eq!(update_status("1.0", "1.1", None, 1, false), "available");
        assert_eq!(update_status("2025", "1.0", None, 1, false), "different");
        assert_eq!(update_status("1.0", "1.0", None, 0, true), "disabled");
    }
}
