use crate::{
    catalog::Package,
    identity::{self, Caller},
    manager::{self, Manager, Result, State},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::Stdio;

pub const NOTICE: &str =
    "Service support is experimental. Report bugs if initialization, startup, or updates fail.";
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Registration {
    pub uid: u32,
    pub name: String,
    pub dependencies: BTreeSet<String>,
}
type Registrations = BTreeMap<String, Registration>;

fn registry(prefix: &Path) -> Result<Registrations> {
    match fs::read(prefix.join(".state/services.json")) {
        Ok(data) => Ok(serde_json::from_slice(&data)?),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(BTreeMap::new()),
        Err(e) => Err(e.into()),
    }
}

pub fn held(prefix: &Path, except: Option<(u32, &str)>) -> Result<BTreeSet<String>> {
    Ok(registry(prefix)?
        .values()
        .filter(|r| except != Some((r.uid, r.name.as_str())))
        .flat_map(|r| r.dependencies.iter().cloned())
        .collect())
}

fn closure(state: &State, name: &str) -> Result<BTreeSet<String>> {
    let mut pending = vec![name.to_owned()];
    let mut result = BTreeSet::new();
    while let Some(name) = pending.pop() {
        if !result.insert(name.clone()) {
            continue;
        }
        let record = state
            .get(&name)
            .ok_or_else(|| format!("{name} is not installed"))?;
        let package = crate::catalog::parse(&serde_json::to_vec(&record.metadata)?)?;
        pending.extend(package.formula.runtime_dependencies());
    }
    Ok(result)
}

pub fn list(prefix: &Path, caller: &Caller) -> Result<()> {
    println!("{NOTICE}");
    for registration in registry(prefix)?.values().filter(|r| r.uid == caller.uid) {
        let mut command = identity::clean_command("/bin/launchctl");
        caller.as_user(&mut command);
        let status = command
            .arg("print")
            .arg(format!(
                "gui/{}/dev.mxcl.bru.{}",
                caller.uid, registration.name
            ))
            .output()?;
        println!(
            "{}\t{}",
            registration.name,
            if status.status.success() {
                "registered"
            } else {
                "not loaded"
            }
        );
    }
    Ok(())
}

pub fn operate(manager: &mut Manager, caller: &Caller, action: &str, name: &str) -> Result<()> {
    // The user-identity worker inherits stdout/stderr. Keep its output clear.
    crate::progress::suspend(|| operate_inner(manager, caller, action, name))
}

fn operate_inner(manager: &mut Manager, caller: &Caller, action: &str, name: &str) -> Result<()> {
    println!("{NOTICE}");
    crate::policy::core_name(name)?;
    let record = manager
        .state
        .get(name)
        .ok_or_else(|| format!("{name} is not installed"))?;
    if record.metadata["service"].is_null() {
        return Err(format!("{name} has no Homebrew service definition").into());
    }
    let mut registrations = registry(&manager.prefix)?;
    let key = format!("{}:{name}", caller.uid);
    let request = json!({"prefix":manager.prefix, "home":caller.home,"uid":caller.uid,
        "name":name,"version":record.version,"metadata":record.metadata,"action":action});
    // Keep the reservation on failure: a failed launch may still have a process.
    if action != "stop" {
        registrations.insert(
            key.clone(),
            Registration {
                uid: caller.uid,
                name: name.into(),
                dependencies: closure(&manager.state, name)?,
            },
        );
        manager::atomic_json(&manager.prefix.join(".state/services.json"), &registrations)?;
    }
    let mut command = identity::clean_command(
        manager
            .prefix
            .join("libexec/bru-worker")
            .to_str()
            .ok_or("invalid worker path")?,
    );
    caller.as_user(&mut command);
    let mut child = command.arg("--service").stdin(Stdio::piped()).spawn()?;
    child
        .stdin
        .take()
        .ok_or("missing service request pipe")?
        .write_all(&serde_json::to_vec(&request)?)?;
    if !child.wait()?.success() {
        return Err(format!("{name}: service operation failed; please report a bug").into());
    }
    if action == "stop" {
        registrations.remove(&key);
        manager::atomic_json(&manager.prefix.join(".state/services.json"), &registrations)?;
    }
    Ok(())
}

/// Redirect mutable service templates into the keg. Actual per-user state is
/// created later by the user-identity worker, never by the package account.
pub fn package_steps(package: &Package, keg: &Path) -> Result<Value> {
    let mut steps = package.metadata["post_install_steps"]
        .as_array()
        .cloned()
        .unwrap_or_default();
    if package.metadata["service"].is_null() {
        return Ok(Value::Array(steps));
    }
    let templates = keg.join(".service-template");
    fs::create_dir_all(templates.join("var"))?;
    fs::create_dir_all(templates.join("etc"))?;
    steps.retain(|step| {
        if step["type"] == "init_data_dir" {
            return false;
        }
        // PostgreSQL's convenience links are not needed by its opt-prefix service.
        !(package.formula.name.starts_with("postgresql@")
            && matches!(step["type"].as_str(), Some("link_dir" | "link_children")))
    });
    fn rewrite(value: &mut Value, templates: &Path) {
        match value {
            Value::String(s) => {
                *s = s
                    .replace("{{var}}", &templates.join("var").to_string_lossy())
                    .replace("{{etc}}", &templates.join("etc").to_string_lossy());
            }
            Value::Array(items) => {
                for item in items {
                    rewrite(item, templates);
                }
            }
            Value::Object(fields) => {
                if let Some(base) = fields
                    .get("base")
                    .and_then(Value::as_str)
                    .filter(|s| *s == "var" || *s == "etc")
                    .map(str::to_owned)
                    && let Some(path) = fields.get("path").and_then(Value::as_str)
                {
                    fields.insert(
                        "path".into(),
                        Value::String(
                            templates
                                .join(base)
                                .join(path)
                                .to_string_lossy()
                                .into_owned(),
                        ),
                    );
                    fields.insert("base".into(), Value::String("absolute".into()));
                }
                for value in fields.values_mut() {
                    rewrite(value, templates);
                }
            }
            _ => (),
        }
    }
    for step in &mut steps {
        rewrite(step, &templates);
    }
    Ok(Value::Array(steps))
}

#[derive(Deserialize)]
pub struct ServiceRequest {
    prefix: PathBuf,
    home: PathBuf,
    uid: u32,
    name: String,
    version: String,
    metadata: Value,
    action: String,
}

pub fn user_worker(request: ServiceRequest) -> Result<()> {
    let caller = Caller::capture()?;
    if caller.uid != request.uid
        || caller.home != request.home
        || request.prefix != Path::new(crate::PREFIX)
    {
        return Err("service request identity/prefix mismatch".into());
    }
    crate::policy::core_name(&request.name)?;
    crate::catalog::component(&request.version)?;
    let label = format!("dev.mxcl.bru.{}", request.name);
    let domain = format!("gui/{}", caller.uid);
    let target = format!("{domain}/{label}");
    let agents = caller.home.join("Library/LaunchAgents");
    let plist_path = agents.join(format!("{label}.plist"));
    if matches!(request.action.as_str(), "stop" | "restart") {
        let print = identity::clean_command("/bin/launchctl")
            .args(["print", &target])
            .output()?;
        if print.status.success() {
            let status = identity::clean_command("/bin/launchctl")
                .args(["bootout", &target])
                .status()?;
            if !status.success() {
                return Err("launchctl bootout failed".into());
            }
        }
        if plist_path.exists() {
            fs::remove_file(&plist_path)?;
        }
        if request.action == "stop" {
            return Ok(());
        }
    }
    if !matches!(request.action.as_str(), "start" | "restart" | "run") {
        return Err("unsupported service operation".into());
    }
    let loaded = identity::clean_command("/bin/launchctl")
        .args(["print", &target])
        .output()?;
    if loaded.status.success() {
        println!("{} is already loaded", request.name);
        return Ok(());
    }
    let service = &request.metadata["service"];
    if service["require_root"] == true {
        return Err("system services are not managed by bru".into());
    }
    let base = caller
        .home
        .join("Library/Application Support/bru/services")
        .join(&request.name);
    for dir in ["etc", "var", "var/log", "logs"] {
        fs::create_dir_all(base.join(dir))?;
    }
    let keg = request
        .prefix
        .join("pkg")
        .join(&request.name)
        .join(&request.version);
    copy_templates(&keg.join("etc"), &base.join("etc"), &request.prefix, &base)?;
    copy_templates(
        &keg.join(".service-template/etc"),
        &base.join("etc"),
        &request.prefix,
        &base,
    )?;
    copy_templates(
        &keg.join(".service-template/var"),
        &base.join("var"),
        &request.prefix,
        &base,
    )?;
    if request.name.starts_with("postgresql@") {
        let data = base.join("var").join(&request.name);
        if !data.join("PG_VERSION").exists() {
            let status = identity::clean_command(
                keg.join("bin/initdb")
                    .to_str()
                    .ok_or("invalid initdb path")?,
            )
            .args(["--encoding=UTF8", "--locale=C", "-D"])
            .arg(&data)
            .status()?;
            if !status.success() {
                return Err(
                    "PostgreSQL initialization failed; existing data has not been removed".into(),
                );
            }
        }
    } else if request.metadata["post_install_steps"]
        .as_array()
        .is_some_and(|steps| steps.iter().any(|s| s["type"] == "init_data_dir"))
    {
        return Err(
            "database initialization for this service needs an adaptation; please report a bug"
                .into(),
        );
    }
    let run = service["run"]
        .as_array()
        .ok_or("unsupported service command; please report a bug")?;
    let mut args = run
        .iter()
        .map(|v| {
            v.as_str()
                .ok_or("non-string service argument")
                .map(|s| expand(s, &request.prefix, &base))
        })
        .collect::<std::result::Result<Vec<_>, _>>()?;
    if args.is_empty() || !Path::new(&args[0]).starts_with(&request.prefix) {
        return Err("service executable must be inside /opt/bru".into());
    }
    if request.name == "nginx" {
        args.extend([
            "-p".into(),
            format!("{}/", base.display()),
            "-c".into(),
            base.join("etc/nginx/nginx.conf")
                .to_string_lossy()
                .into_owned(),
        ]);
    }
    let mut dict = plist::Dictionary::new();
    dict.insert("Label".into(), label.into());
    dict.insert(
        "ProgramArguments".into(),
        plist::Value::Array(args.into_iter().map(plist::Value::String).collect()),
    );
    dict.insert("RunAtLoad".into(), true.into());
    dict.insert(
        "KeepAlive".into(),
        service["keep_alive"]["always"]
            .as_bool()
            .unwrap_or(false)
            .into(),
    );
    dict.insert(
        "WorkingDirectory".into(),
        base.to_string_lossy().into_owned().into(),
    );
    dict.insert(
        "StandardOutPath".into(),
        base.join("logs/stdout.log")
            .to_string_lossy()
            .into_owned()
            .into(),
    );
    dict.insert(
        "StandardErrorPath".into(),
        base.join("logs/stderr.log")
            .to_string_lossy()
            .into_owned()
            .into(),
    );
    let mut env = plist::Dictionary::new();
    env.insert(
        "HOME".into(),
        caller.home.to_string_lossy().into_owned().into(),
    );
    env.insert(
        "PATH".into(),
        format!(
            "{}/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            request.prefix.display()
        )
        .into(),
    );
    if let Some(vars) = service["environment_variables"].as_object() {
        for (key, value) in vars {
            if let Some(value) = value.as_str() {
                env.insert(key.clone(), expand(value, &request.prefix, &base).into());
            }
        }
    }
    dict.insert("EnvironmentVariables".into(), env.into());
    service_options(&mut dict, service, &request.prefix, &base)?;
    fs::create_dir_all(&agents)?;
    let destination = if request.action == "run" {
        base.join("run.plist")
    } else {
        plist_path
    };
    let temp =
        tempfile::NamedTempFile::new_in(destination.parent().ok_or("missing plist parent")?)?;
    plist::to_writer_xml(temp.as_file(), &plist::Value::Dictionary(dict))?;
    temp.persist(&destination)?;
    if !identity::clean_command("/bin/launchctl")
        .arg("bootstrap")
        .arg(&domain)
        .arg(&destination)
        .status()?
        .success()
    {
        return Err("launchctl bootstrap failed (check port conflicts and service logs); please report a bug".into());
    }
    println!(
        "{} loaded. Logs: {}",
        request.name,
        base.join("logs").display()
    );
    Ok(())
}

fn expand(value: &str, prefix: &Path, base: &Path) -> String {
    value
        .replace("$HOMEBREW_PREFIX/var", &base.join("var").to_string_lossy())
        .replace("$HOMEBREW_PREFIX/etc", &base.join("etc").to_string_lossy())
        .replace("$HOMEBREW_PREFIX", &prefix.to_string_lossy())
        .replace(
            &format!("{}/var", prefix.display()),
            &base.join("var").to_string_lossy(),
        )
        .replace(
            &format!("{}/etc", prefix.display()),
            &base.join("etc").to_string_lossy(),
        )
}

fn copy_templates(source: &Path, target: &Path, prefix: &Path, base: &Path) -> Result<()> {
    if !source.is_dir() {
        return Ok(());
    }
    for entry in walkdir::WalkDir::new(source).follow_links(false) {
        let entry = entry?;
        let path = target.join(entry.path().strip_prefix(source)?);
        if entry.file_type().is_symlink() {
            return Err("service template contains a symlink; adaptation required".into());
        }
        if entry.file_type().is_dir() {
            fs::create_dir_all(path)?;
        } else if !path.exists() {
            let bytes = fs::read(entry.path())?;
            let bytes = match String::from_utf8(bytes) {
                Ok(s) => expand(&s, prefix, base).into_bytes(),
                Err(e) => e.into_bytes(),
            };
            fs::write(path, bytes)?;
        }
    }
    Ok(())
}

fn service_options(
    dict: &mut plist::Dictionary,
    service: &Value,
    prefix: &Path,
    base: &Path,
) -> Result<()> {
    if let Some(keep) = service["keep_alive"].as_object() {
        if let Some(always) = keep.get("always").and_then(Value::as_bool) {
            dict.insert("KeepAlive".into(), always.into());
        } else {
            let mut conditions = plist::Dictionary::new();
            for (key, launchd) in [
                ("successful_exit", "SuccessfulExit"),
                ("crashed", "Crashed"),
            ] {
                if let Some(value) = keep.get(key).and_then(Value::as_bool) {
                    conditions.insert(launchd.into(), value.into());
                }
            }
            if conditions.len() != keep.len() {
                return Err("unsupported keep_alive condition; please report a bug".into());
            }
            dict.insert("KeepAlive".into(), conditions.into());
        }
    }
    for (key, launchd) in [
        ("process_type", "ProcessType"),
        ("input_path", "StandardInPath"),
    ] {
        if let Some(value) = service[key].as_str() {
            let value = if key == "process_type" {
                let mut chars = value.chars();
                chars
                    .next()
                    .map(|c| c.to_uppercase().to_string() + chars.as_str())
                    .unwrap_or_default()
            } else {
                expand(value, prefix, base)
            };
            dict.insert(launchd.into(), value.into());
        }
    }
    for (key, launchd) in [
        ("interval", "StartInterval"),
        ("restart_delay", "ThrottleInterval"),
        ("stop_timeout", "ExitTimeOut"),
        ("nice", "Nice"),
    ] {
        if let Some(value) = service[key].as_i64() {
            dict.insert(launchd.into(), value.into());
        }
    }
    for (key, launchd) in [
        ("working_dir", "WorkingDirectory"),
        ("log_path", "StandardOutPath"),
        ("error_log_path", "StandardErrorPath"),
    ] {
        if let Some(value) = service[key].as_str() {
            let value = expand(value, prefix, base);
            let path = Path::new(&value);
            if key == "working_dir" {
                if path.starts_with(base) {
                    fs::create_dir_all(path)?;
                }
            } else {
                if !path.starts_with(base) {
                    return Err(
                        "service log path must be in its user data directory; please report a bug"
                            .into(),
                    );
                }
                fs::create_dir_all(path.parent().ok_or("missing log parent")?)?;
            }
            dict.insert(launchd.into(), value.into());
        }
    }
    if let Some(cron) = service["cron"].as_str() {
        let parts: Vec<_> = cron.split_whitespace().collect();
        if parts.len() != 5 {
            return Err("invalid service cron schedule".into());
        }
        let mut calendar = plist::Dictionary::new();
        for ((part, key), maximum) in parts
            .iter()
            .zip(["Minute", "Hour", "Day", "Month", "Weekday"])
            .zip([59, 23, 31, 12, 7])
        {
            if *part == "*" {
                continue;
            }
            let value: u64 = part.parse().map_err(
                |_| "complex cron expressions need a service adaptation; please report a bug",
            )?;
            if value > maximum {
                return Err("invalid service calendar value".into());
            }
            calendar.insert(key.into(), value.into());
        }
        dict.insert("StartCalendarInterval".into(), calendar.into());
    }
    if !service["sockets"].is_null() {
        dict.insert(
            "Sockets".into(),
            sockets(&service["sockets"], prefix, base)?,
        );
    }
    Ok(())
}

pub fn registered_names(prefix: &Path, caller: &Caller) -> Result<Vec<String>> {
    Ok(registry(prefix)?
        .values()
        .filter(|r| r.uid == caller.uid)
        .map(|r| r.name.clone())
        .collect())
}

pub fn cleanup(manager: &mut Manager, caller: &Caller) -> Result<()> {
    for name in registered_names(&manager.prefix, caller)? {
        let mut command = identity::clean_command("/bin/launchctl");
        caller.as_user(&mut command);
        let output = command
            .args(["print", &format!("gui/{}/dev.mxcl.bru.{name}", caller.uid)])
            .output()?;
        if !output.status.success() {
            operate(manager, caller, "stop", &name)?;
        }
    }
    Ok(())
}

fn sockets(value: &Value, prefix: &Path, base: &Path) -> Result<plist::Value> {
    let entries = if let Some(address) = value.as_str() {
        BTreeMap::from([("Listeners".to_string(), address.to_string())])
    } else {
        value
            .as_object()
            .ok_or("invalid service sockets")?
            .iter()
            .map(|(key, address)| {
                address
                    .as_str()
                    .map(|s| (key.clone(), s.to_string()))
                    .ok_or("invalid socket address")
            })
            .collect::<std::result::Result<BTreeMap<_, _>, _>>()?
    };
    let mut result = plist::Dictionary::new();
    for (name, address) in entries {
        let mut socket = plist::Dictionary::new();
        if let Some(path) = address.strip_prefix("unix://") {
            let path = expand(path, prefix, base);
            if !Path::new(&path).starts_with(base) {
                return Err("Unix socket must be inside the service's user directory".into());
            }
            fs::create_dir_all(
                Path::new(&path)
                    .parent()
                    .ok_or("missing socket directory")?,
            )?;
            socket.insert("SockPathName".into(), path.into());
            socket.insert("SockFamily".into(), "Unix".into());
            socket.insert("SockType".into(), "stream".into());
        } else {
            let (protocol, address) = address
                .split_once("://")
                .ok_or("socket URL must include its protocol")?;
            let kind = match protocol {
                "tcp" => "stream",
                "udp" => "dgram",
                _ => return Err("unsupported service socket protocol".into()),
            };
            let (host, port) = address
                .rsplit_once(':')
                .ok_or("socket URL must include a port")?;
            let port: u16 = port.parse()?;
            let host = host.trim_start_matches('[').trim_end_matches(']');
            socket.insert("SockNodeName".into(), host.into());
            socket.insert("SockServiceName".into(), port.to_string().into());
            socket.insert("SockType".into(), kind.into());
            socket.insert("SockProtocol".into(), protocol.to_uppercase().into());
            socket.insert(
                "SockFamily".into(),
                if host.contains(':') { "IPv6" } else { "IPv4" }.into(),
            );
        }
        socket.insert("SockPassive".into(), true.into());
        result.insert(name, socket.into());
    }
    Ok(result.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn service_paths_and_restart_conditions_are_preserved() {
        let root = tempfile::tempdir().unwrap();
        let mut dict = plist::Dictionary::new();
        service_options(
            &mut dict,
            &json!({"keep_alive":{"crashed":true},"stop_timeout":120,
            "log_path":"$HOMEBREW_PREFIX/var/log/postgres.log", "interval":300}),
            Path::new("/opt/bru"),
            root.path(),
        )
        .unwrap();
        assert_eq!(
            dict["KeepAlive"].as_dictionary().unwrap()["Crashed"].as_boolean(),
            Some(true)
        );
        assert_eq!(dict["ExitTimeOut"].as_unsigned_integer(), Some(120));
        assert!(
            dict["StandardOutPath"]
                .as_string()
                .unwrap()
                .starts_with(root.path().to_str().unwrap())
        );
    }
}
