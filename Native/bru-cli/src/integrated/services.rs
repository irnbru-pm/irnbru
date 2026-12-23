use super::request;
use crate::{
    Result,
    component, hash,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{ffi::CStr, os::unix::process::CommandExt, path::Path, process::Command};

const USAGE: &str =
    "Usage: bru services [list [--json] | info FORMULA [--json] | run|start|restart|stop FORMULA]";

pub(super) fn execute(name: &str, version: &str, generation: &str) -> Result<()> {
    Err(
        service_command(Path::new(crate::PREFIX), name, version, generation)?
            .exec()
            .into(),
    )
}

fn service_command(prefix: &Path, name: &str, version: &str, generation: &str) -> Result<Command> {
    component(name)?;
    component(version)?;
    let keg = prefix.join("pkg").join(name).join(version);
    if prefix.join("opt").join(name).canonicalize()? != keg {
        return Err("registered service version is no longer active".into());
    }
    #[derive(Deserialize)]
    struct Receipt {
        identity: String,
    }
    let receipt: Receipt =
        serde_json::from_reader(std::fs::File::open(keg.join(".irnbru-receipt.json"))?)?;
    if hash(receipt.identity.as_bytes()) != generation {
        return Err("registered service generation has changed".into());
    }
    #[derive(Deserialize)]
    struct Identity { name: String, version: String, recipe: String, service: Option<Service> }
    #[derive(Deserialize)]
    struct Service { arguments: Vec<String>, prefix_workdir: bool, unsupported: Option<String> }
    let id: Identity = serde_json::from_str(&receipt.identity)?;
    if id.name != name || id.version != version || id.recipe != "full-bottle-v7" {
        return Err("invalid service receipt".into());
    }
    let service = id.service.ok_or("missing service definition")?;
    let (program, args) = service
        .arguments
        .split_first()
        .ok_or("unsupported service")?;
    let executable = keg.join(program);
    if service.unsupported.is_some()
        || executable.canonicalize()? != executable
        || !executable.starts_with(&keg)
    {
        return Err("invalid service executable".into());
    }
    let mut command = Command::new(executable);
    if service.prefix_workdir {
        command.current_dir(prefix);
    }
    command.args(args);
    Ok(command)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    name: String,
    registered: bool,
    loaded: bool,
    pid: Option<i32>,
    exit_code: Option<i32>,
    arguments: Option<Vec<String>>,
    working_directory: Option<String>,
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
        let dir = if self.registered {
            "Library/LaunchAgents"
        } else {
            "Library/Application Support/dev.mxcl.irnbru/Services"
        };
        let path = home.join(dir).join(format!("{label}.plist"));
        let file = (self.registered || self.loaded).then_some(path);
        let mut value = json!({"name": self.name, "status": status, "exit_code": self.exit_code,
            "user": (self.loaded || self.registered).then_some(user), "file": file});
        if info {
            for (key, field) in json!({"service_name": label,"running":self.pid.is_some(),"loaded":self.loaded,
                "schedulable":false,"pid":self.pid,"registered":self.registered,"loaded_file":self.loaded.then_some(file)}).as_object().unwrap() {
                value[key] = field.clone();
            }
            if let Some(args) = &self.arguments {
                let command = args
                    .iter()
                    .map(|arg| {
                        if !arg.is_empty()
                            && arg
                                .bytes()
                                .all(|b| b.is_ascii_alphanumeric() || b"/.@_-+=:".contains(&b))
                        {
                            arg.clone()
                        } else {
                            format!("'{}'", arg.replace(char::from(39), "'\\''"))
                        }
                    })
                    .collect::<Vec<_>>()
                    .join(" ");
                value["command"] = command.into();
                value["working_dir"] = json!(self.working_directory);
                for key in ["root_dir", "log_path", "error_log_path", "interval", "cron"] {
                    value[key] = Value::Null;
                }
            }
        }
        value
    }
}

pub(super) fn run(args: &[String]) -> Result<()> {
    if matches!(args, [flag] if flag == "-h" || flag == "--help") {
        outln!("{USAGE}");
        return Ok(());
    }
    let mut words = Vec::new();
    let mut json = false;
    for arg in args {
        match arg.as_str() {
            "--json" if !json => json = true,
            option if option.starts_with('-') => {
                return Err(format!("unsupported services option {option}").into());
            }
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
        if json {
            return Err("--json is supported for services list and info".into());
        }
        let reply = request(&format!("service-{verb}"), target.unwrap())?;
        outln!(
            "{}",
            reply["result"].as_str().ok_or("invalid service reply")?
        );
        return Ok(());
    }
    let reply = request("services", "")?;
    let rows: Vec<Row> = serde_json::from_value(reply["services"].clone())?;
    let account = unsafe { libc::getpwuid(libc::getuid()).as_ref() }.ok_or("unknown user")?;
    let user = unsafe { CStr::from_ptr(account.pw_name) }.to_str()?;
    let home = Path::new(unsafe { CStr::from_ptr(account.pw_dir) }.to_str()?);
    let records: Vec<_> = rows
        .iter()
        .filter(|row| target.is_none_or(|name| row.name == name))
        .map(|row| row.description(user, home, verb == "info"))
        .collect();
    if target.is_some() && records.is_empty() {
        return Err("no eligible or registered service for this formula".into());
    }
    if json {
        outln!("{}", serde_json::to_string_pretty(&records)?);
    } else if verb == "info" {
        let r = &records[0];
        outln!(
            "{} ({})",
            r["name"].as_str().unwrap(),
            r["service_name"].as_str().unwrap()
        );
        outln!(
            "Running: {}\nLoaded: {}\nSchedulable: false\nRegistered at login: {}",
            r["running"], r["loaded"], r["registered"]
        );
        if let Some(pid) = r["pid"].as_i64() {
            outln!("User: {user}\nPID: {pid}");
        }
        if let Some(code) = r["exit_code"].as_i64() {
            outln!("Last exit code: {code}");
        }
    } else if !records.is_empty() {
        let width = records
            .iter()
            .filter_map(|r| r["name"].as_str())
            .map(str::len)
            .max()
            .unwrap()
            .max(4);
        outln!("{:width$} {:10} {:8} File", "Name", "Status", "User");
        for r in records {
            let mut status = r["status"].as_str().unwrap().to_owned();
            if status == "error" {
                status = format!("error {}", r["exit_code"]);
            }
            let file =
                r["file"]
                    .as_str()
                    .unwrap_or("")
                    .replacen(home.to_string_lossy().as_ref(), "~", 1);
            outln!(
                "{:width$} {:10} {:8} {}",
                r["name"].as_str().unwrap(),
                status,
                r["user"].as_str().unwrap_or(""),
                file
            );
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, os::unix::fs::symlink};

    #[test]
    fn launch_requires_active_keg_and_reviewed_generation() {
        let temp = tempfile::tempdir().unwrap();
        let prefix = temp.path().canonicalize().unwrap();
        let keg = prefix.join("pkg/fixture/1");
        fs::create_dir_all(keg.join("bin")).unwrap();
        fs::create_dir(prefix.join("opt")).unwrap();
        symlink(&keg, prefix.join("opt/fixture")).unwrap();
        fs::write(keg.join("bin/fixture"), []).unwrap();
        let identity = json!({
            "name":"fixture","version":"1","recipe":"full-bottle-v7","metadata_digest":"a".repeat(64),
            "bottle_url":"","bottle_digest":"b".repeat(64),"bottle_tag":"all","keg_only":false,"dependencies":[],
            "service":{"arguments":["bin/fixture","a b"],"keep_alive":true,"prefix_workdir":true}
        }).to_string();
        let receipt = keg.join(".irnbru-receipt.json");
        fs::write(&receipt, json!({"identity":identity}).to_string()).unwrap();
        let generation = hash(identity.as_bytes());
        let command = service_command(&prefix, "fixture", "1", &generation).unwrap();
        assert_eq!(command.get_program(), keg.join("bin/fixture"));
        assert_eq!(command.get_args().collect::<Vec<_>>(), ["a b"]);
        assert_eq!(command.get_current_dir(), Some(prefix.as_path()));
        fs::write(
            &receipt,
            json!({"identity":identity.replace("a b","changed")}).to_string(),
        )
        .unwrap();
        assert!(service_command(&prefix, "fixture", "1", &generation).is_err());
        fs::remove_file(prefix.join("opt/fixture")).unwrap();
        assert!(service_command(&prefix, "fixture", "1", &generation).is_err());
    }

    #[test]
    fn list_and_info_distinguish_registration_from_running() {
        let row = Row {
            name: "fixture".into(),
            registered: false,
            loaded: true,
            pid: Some(10),
            exit_code: Some(0),
            arguments: None,
            working_directory: None,
        };
        let list = row.description("test", Path::new("/Users/test"), false);
        assert_eq!(list.as_object().unwrap().len(), 5);
        assert_eq!(list["status"], "started");
        let info = row.description("test", Path::new("/Users/test"), true);
        assert_eq!(
            (info["running"].as_bool(), info["registered"].as_bool()),
            (Some(true), Some(false))
        );
    }
}
