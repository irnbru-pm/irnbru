//! The existing Rust CLI/resolver with publication delegated to IrnBru, never Manager.
use crate::{
    catalog::{Catalog, PackageSource},
    cli,
    manager::Result,
    policy,
};
use serde_json::Value;
use std::ffi::{CStr, CString};

unsafe extern "C" {
    fn bru_package_request(
        operation: *const libc::c_char,
        name: *const libc::c_char,
    ) -> *mut libc::c_char;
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
        return Err(error.to_owned().into());
    }
    Ok(value)
}

pub fn run() -> Result<()> {
    if unsafe {
        libc::getuid() == 0
            || libc::getuid() != libc::geteuid()
            || libc::getgid() != libc::getegid()
    } {
        return Err("run bru as your normal user, without sudo or setuid".into());
    }
    let mut argv = std::env::args_os();
    let program = argv.next().unwrap_or_default();
    let (_, args) = cli::invocation(&program, argv.collect())?;
    let args = args
        .into_iter()
        .map(|a| a.into_string().map_err(|_| "arguments must be UTF-8"))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    match args.as_slice() {
        [] => help(),
        [flag] if flag == "--help" || flag == "-h" => help(),
        [flag] if flag == "--version" || flag == "-v" => println!("bru {} (IrnBru integration)", env!("CARGO_PKG_VERSION")),
        [flag] if flag == "--prefix" => println!("{}", crate::PREFIX),
        [command, names @ ..] if command == "plan" && !names.is_empty() => {
            crate::cancel::install()?;
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
            for package in runtime.block_on(Catalog::new()?.resolve(names))? {
                match package.source {
                    PackageSource::Isotope => println!("{}\tAutomic Vault Isotope\tversion selected by IrnBru", package.formula.name),
                    PackageSource::Homebrew => println!("{}\t{}\thomebrew/core", package.formula.name, package.formula.effective_version()),
                }
            }
            println!("Plan only; installation will resolve and review a fresh concrete candidate.");
        }
        [command] if command == "list" || command == "status" => status()?,
        [command, flag] if command == "list" && flag == "--all" => status()?,
        [command, names @ ..] if command == "install" && !names.is_empty() => {
            // Validate the complete request before any package can be published.
            for name in names {
                policy::core_name(name)?;
            }
            for name in names {
                println!("Review {name} installation in IrnBru…");
                let reply = request(if matches!(name.as_str(), "jq" | "gh") { "install" } else { "bottle-install" }, name)?;
                println!("{}", reply["result"].as_str().ok_or("invalid install response")?);
            }
        }
        _ => return Err("operation not integrated yet; use bru --help. The standalone mutation backend is disabled.".into()),
    }
    Ok(())
}

fn status() -> Result<()> {
    let inventory = request("bottles", "")?;
    for package in inventory["packages"]
        .as_array()
        .ok_or("invalid bottle inventory")?
    {
        println!(
            "{}\t{}\t{}",
            package["name"].as_str().ok_or("invalid package name")?,
            package["version"].as_str().ok_or("invalid version")?,
            package["path"].as_str().ok_or("invalid package path")?
        );
    }
    for name in ["jq", "gh"] {
        let value = request("state", name)?;
        if let Some(version) = value["installed"]["version"].as_str() {
            println!("{name}\t{version}\t/opt/bru/bin/{name}");
        }
    }
    Ok(())
}

fn help() {
    println!(
        "bru — Homebrew bottles with IrnBru\n\n  plan FORMULA...       Resolve core bottles, with the gh Isotope override\n  install FORMULA...    Approve a protected core bottle or reviewed Isotope\n  list [--all]         List packages from the current protected publisher\n  --prefix             Print the installation prefix\n  --version            Print the Rust bru version\n\nUnique command prefixes and --brew compatibility use the existing bru parser.\nUpgrades, removal, exec and services are not connected to the new publisher yet."
    );
}
