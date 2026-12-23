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
use bru_types::{inventory, require_normal_user};
mod services;
mod rustup;

use crate::{
    Result,
    cli,
};
use serde_json::Value;
use std::ffi::{CStr, CString};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

unsafe extern "C" {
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

fn helper_setup_needed(message: &str) -> bool {
    message == "Installer unavailable."
        || message == "Installer disconnected."
        || message == "Package service unavailable. Open the current IrnBru app."
        || message.starts_with("Installer disconnected; installation review canceled.")
        || message.starts_with("Cannot connect to the IrnBru installer.")
}

pub fn offer_helper_setup(error: &(dyn std::error::Error + 'static)) -> bool {
    let Some(error) = error.downcast_ref::<PackageServiceFailure>() else { return false };
    if !helper_setup_needed(&error.0) { return false; }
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
            .args(["--input-type=commonjs", "-e", concat!(include_str!("../../bru-types/src/npm-selection.cjs"), "\n", include_str!("integrated/npm.cjs")), "--", tool])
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
    match args.as_slice() {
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
        [command] if command == "list" => status()?,
        [command, flag] if command == "list" && flag == "--all" => status()?,
        [command, names @ ..] if matches!(command.as_str(), "list" | "--prefix") && !names.is_empty() => {
            if command == "--prefix" && names.len() != 1 { return Err("--prefix accepts one formula".into()); }
            let prefix = std::path::Path::new(crate::PREFIX);
            let plan = request("plan", &serde_json::to_string(&args)?)?;
            for name in serde_json::from_value::<Vec<String>>(plan["names"].clone())? {
                let opt = prefix.join("opt").join(&name);
                let directory = if opt.is_dir() {
                    if command == "--prefix" { outln!("{}", opt.display()); continue; }
                    opt.canonicalize()?
                } else {
                    let tool = bru_types::managed_tool(&name).ok_or_else(|| format!("{name} is not installed"))?;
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
        [tap, preview, ..] if tap == "tap" && preview == "preview" => {
            use std::os::unix::process::CommandExt;
            let worker = std::env::current_exe()?.with_file_name("bru-prepare");
            let worker = if cfg!(debug_assertions) && worker.exists() { worker } else {
                "/Applications/IrnBru.app/Contents/Library/PrivilegedHelperTools/bru-prepare".into()
            };
            return Err(std::process::Command::new(worker).args(&args).exec().into());
        }
        [command, ..] if matches!(command.as_str(), "install" | "upgrade" | "uninstall" | "cleanup" | "outdated" | "plan") => {
            if command == "outdated" && args.len() > 1 && args != ["outdated", "--refresh"] {
                return Err("Usage: bru outdated [--refresh]".into());
            }
            if args == ["upgrade"] || args == ["outdated", "--refresh"] { eprintln!("irnbru: Checking for outdated packages…"); }
            let plan = request("plan", &serde_json::to_string(&args)?)?;
            if let Some(text) = plan["output"].as_str() {
                use std::io::Write;
                display_result(std::io::stdout().write_all(text.as_bytes()))?;
            }
            if let Some(message) = plan["notice"].as_str() { eprintln!("irnbru: {message}"); }
            if let Some(operation) = plan["operation"].as_str() {
                let subject = plan["subject"].as_str().ok_or("invalid package plan")?;
                let result = request(operation, subject)?;
                outln!("{}", result["result"].as_str().ok_or("invalid package response")?);
            }
            if let Some(error) = plan["failure"].as_str() { return Err(error.to_owned().into()); }
        }
        _ => return Err("unsupported command; use bru --help".into()),
    }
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
  outdated [--refresh]   List outdated Homebrew packages and Isotopes from cache
                         Use --refresh to check now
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

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn helper_setup_is_only_offered_for_transport_failures() {
        for message in ["Installer unavailable.", "Installer disconnected; installation review canceled. Reopen IrnBru and refresh Packages before retrying.", "Cannot connect to the IrnBru installer. XPC error", "Package service unavailable. Open the current IrnBru app."] {
            assert!(helper_setup_needed(message));
        }
        for message in ["Installation canceled.", "node is running", "Bottle preparation failed", "Installation request timed out. Refresh Packages before retrying; publication may have completed."] {
            assert!(!helper_setup_needed(message));
        }
    }

}
