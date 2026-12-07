use super::request;
use crate::{Result, catalog::component, preparation::{Identity, hash}};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{ffi::CStr, os::unix::process::CommandExt, path::Path, process::Command};

const USAGE: &str = "Usage: bru services [list [--json] | info FORMULA [--json] | run|start|restart|stop FORMULA]";

pub(super) fn execute(name: &str, version: &str, generation: &str) -> Result<()> {
    component(name)?;
    component(version)?;
    let prefix = Path::new(crate::PREFIX);
    let keg = prefix.join("pkg").join(name).join(version);
    if prefix.join("opt").join(name).canonicalize()? != keg {
        return Err("registered service version is no longer active".into());
    }
    #[derive(Deserialize)]
    struct Receipt { identity: String }
    let receipt: Receipt = serde_json::from_reader(std::fs::File::open(keg.join(".irnbru-receipt.json"))?)?;
    if hash(receipt.identity.as_bytes()) != generation { return Err("registered service generation has changed".into()); }
    let id: Identity = serde_json::from_str(&receipt.identity)?;
    if id.name != name || id.version != version || id.recipe != "full-bottle-v7" { return Err("invalid service receipt".into()); }
    let service = id.service.ok_or("missing service definition")?;
    let (program, args) = service.arguments.split_first().ok_or("unsupported service")?;
    let executable = keg.join(program);
    if service.unsupported.is_some() || executable.canonicalize()? != executable || !executable.starts_with(&keg) {
        return Err("invalid service executable".into());
    }
    let mut command = Command::new(executable);
    if service.prefix_workdir { command.current_dir(prefix); }
    Err(command.args(args).exec().into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    name: String, registered: bool, loaded: bool, pid: Option<i32>, exit_code: Option<i32>,
}

impl Row {
    fn description(&self, user: &str, home: &Path, info: bool) -> Value {
        let status = match (self.pid, self.loaded, self.exit_code) {
            (Some(_), _, _) => "started",
            (_, false, _) => "none",
            (_, _, Some(0)) => "stopped",
            (_, _, Some(_)) => "error",
            _ => "unknown",
        };
        let label = format!("dev.mxcl.irnbru.formula.{}", self.name);
        let dir = if self.registered { "Library/LaunchAgents" } else { "Library/Application Support/dev.mxcl.irnbru/Services" };
        let path = home.join(dir).join(format!("{label}.plist"));
        let file = (self.registered || self.loaded).then_some(path);
        let mut value = json!({"name": self.name, "status": status, "exit_code": self.exit_code,
            "user": (self.loaded || self.registered).then_some(user), "file": file});
        if info {
            for (key, field) in json!({"service_name": label,"running":self.pid.is_some(),"loaded":self.loaded,
                "schedulable":false,"pid":self.pid,"registered":self.registered,"loaded_file":self.loaded.then_some(file)}).as_object().unwrap() {
                value[key] = field.clone();
            }
        }
        value
    }
}

pub(super) fn run(args: &[String]) -> Result<()> {
    if matches!(args, [flag] if flag == "-h" || flag == "--help") { println!("{USAGE}"); return Ok(()); }
    let mut words = Vec::new();
    let mut json = false;
    for arg in args {
        match arg.as_str() {
            "--json" if !json => json = true,
            option if option.starts_with('-') => return Err(format!("unsupported services option {option}").into()),
            arg => words.push(arg),
        }
    }
    let (verb, target) = match words.as_slice() {
        [] | ["list" | "ls"] => ("list", None),
        [verb @ ("info" | "run" | "start" | "restart" | "stop"), name] => {
            let name = name.strip_prefix("homebrew/core/").unwrap_or(name);
            component(name)?;
            (*verb, Some(name))
        }
        _ => return Err(USAGE.into()),
    };
    if !matches!(verb, "list" | "info") {
        if json { return Err("--json is supported for services list and info".into()); }
        let reply = request(&format!("service-{verb}"), target.unwrap())?;
        println!("{}", reply["result"].as_str().ok_or("invalid service reply")?);
        return Ok(());
    }
    let reply = request("services", "")?;
    let rows: Vec<Row> = serde_json::from_value(reply["services"].clone())?;
    let account = unsafe { libc::getpwuid(libc::getuid()).as_ref() }.ok_or("unknown user")?;
    let user = unsafe { CStr::from_ptr(account.pw_name) }.to_str()?;
    let home = Path::new(unsafe { CStr::from_ptr(account.pw_dir) }.to_str()?);
    let records: Vec<_> = rows.iter().filter(|row| target.is_none_or(|name| row.name == name))
        .map(|row| row.description(user, home, verb == "info")).collect();
    if target.is_some() && records.is_empty() { return Err("no eligible or registered service for this formula".into()); }
    if json { println!("{}", serde_json::to_string_pretty(&records)?); }
    else if verb == "info" {
        let r = &records[0];
        println!("{} ({})", r["name"].as_str().unwrap(), r["service_name"].as_str().unwrap());
        println!("Running: {}\nLoaded: {}\nSchedulable: false\nRegistered at login: {}", r["running"], r["loaded"], r["registered"]);
        if let Some(pid) = r["pid"].as_i64() { println!("User: {user}\nPID: {pid}"); }
        if let Some(code) = r["exit_code"].as_i64() { println!("Last exit code: {code}"); }
    } else if !records.is_empty() {
        let width = records.iter().filter_map(|r| r["name"].as_str()).map(str::len).max().unwrap().max(4);
        println!("{:width$} {:10} {:8} File", "Name", "Status", "User");
        for r in records {
            let mut status = r["status"].as_str().unwrap().to_owned();
            if status == "error" { status = format!("error {}", r["exit_code"]); }
            let file = r["file"].as_str().unwrap_or("").replacen(home.to_string_lossy().as_ref(), "~", 1);
            println!("{:width$} {:10} {:8} {}", r["name"].as_str().unwrap(), status, r["user"].as_str().unwrap_or(""), file);
        }
    }
    Ok(())
}
