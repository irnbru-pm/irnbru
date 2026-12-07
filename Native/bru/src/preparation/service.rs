// Translate only launchd behavior that our helper can reproduce exactly.
use super::*;
use serde_json::Value;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BottleService {
    pub arguments: Vec<String>,
    pub keep_alive: bool,
    pub prefix_workdir: bool,
    pub unsupported: Option<String>,
}

pub(super) fn definition(package: &crate::catalog::Package) -> Option<BottleService> {
    if package.source != PackageSource::Homebrew {
        return None;
    }
    let value = package.metadata.get("service").filter(|v| !v.is_null())?;
    Some(
        parse(&package.formula.name, value).unwrap_or_else(|field| BottleService {
            arguments: vec![],
            keep_alive: false,
            prefix_workdir: false,
            unsupported: Some(field),
        }),
    )
}

fn parse(name: &str, value: &Value) -> std::result::Result<BottleService, String> {
    let object = value.as_object().ok_or("service")?;
    if let Some(field) = object.keys().find(|k| {
        !matches!(
            k.as_str(),
            "run" | "run_type" | "working_dir" | "keep_alive"
        )
    }) {
        return Err(field
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '_')
            .take(80)
            .collect());
    }
    if object.get("run_type").is_some_and(|v| v != "immediate") {
        return Err("run_type".into());
    }
    let keep_alive = match object.get("keep_alive") {
        None => false,
        Some(Value::Bool(value)) => *value,
        Some(v) if v.as_object().is_some_and(|o| o.len() == 1) => {
            v["always"].as_bool().ok_or("keep_alive")?
        }
        _ => return Err("keep_alive".into()),
    };
    let prefix_workdir = match object.get("working_dir") {
        None => false,
        Some(v) if v == "$HOMEBREW_PREFIX" => true,
        _ => return Err("working_dir".into()),
    };
    let mut arguments: Vec<String> =
        serde_json::from_value(value["run"].clone()).map_err(|_| "run")?;
    let prefix = format!("$HOMEBREW_PREFIX/opt/{name}/");
    let program = arguments
        .first()
        .and_then(|s| s.strip_prefix(&prefix))
        .ok_or("run")?
        .to_owned();
    if !program.split_once('/').is_some_and(|(dir, exe)| {
        matches!(dir, "bin" | "sbin") && crate::catalog::component(exe).is_ok()
    }) || arguments.len() > 64
        || arguments
            .iter()
            .skip(1)
            .any(|s| s.contains('$') || s.len() > 2048 || s.chars().any(char::is_control))
    {
        return Err("run".into());
    }
    arguments[0] = program;
    Ok(BottleService {
        arguments,
        keep_alive,
        prefix_workdir,
        unsupported: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn translates_immediate_service_without_dropping_unknown_fields() {
        let mut value = json!({"run":["$HOMEBREW_PREFIX/opt/memcached/bin/memcached","-l","localhost"],
            "keep_alive":{"always":true},"working_dir":"$HOMEBREW_PREFIX","run_type":"immediate"});
        let service = parse("memcached", &value).unwrap();
        assert_eq!(service.arguments, ["bin/memcached", "-l", "localhost"]);
        assert!(service.keep_alive && service.prefix_workdir);
        value["require_root"] = true.into();
        assert_eq!(parse("memcached", &value).unwrap_err(), "require_root");
    }
}
