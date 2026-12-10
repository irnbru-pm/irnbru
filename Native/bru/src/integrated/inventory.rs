//! Display the active installation using public links and generation receipts.
use crate::{Result, catalog::component, policy::core_name};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use std::{fs, io::ErrorKind, path::Path};

type Row = (String, String, String);

#[derive(Deserialize)]
struct BottleReceipt {
    identity: String,
}

#[derive(Deserialize)]
struct BottleIdentity {
    name: String,
    version: String,
    recipe: Option<String>,
    bottle_url: Option<String>,
}

#[derive(Deserialize)]
struct Version {
    version: String,
}

#[derive(Deserialize)]
struct GitHubReceipt {
    catalog: Version,
}

#[derive(Deserialize)]
struct AwsReceipt {
    manifest: String,
}

fn receipt<T: serde::de::DeserializeOwned>(path: &Path) -> Result<T> {
    let data = fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    serde_json::from_slice(&data)
        .map_err(|e| format!("invalid receipt {}: {e}", path.display()).into())
}

pub(super) fn rows(prefix: &Path) -> Result<Vec<Row>> {
    let mut rows = Vec::new();
    let opt = prefix.join("opt");
    let entries = match fs::read_dir(&opt) {
        Ok(entries) => Some(entries),
        Err(e) if e.kind() == ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    for entry in entries.into_iter().flatten() {
        let entry = entry?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| "invalid bottle name")?;
        core_name(&name)?;
        let link = match fs::read_link(entry.path()) {
            Ok(link) => link,
            Err(e) if e.kind() == ErrorKind::NotFound => continue,
            Err(e) => return Err(e.into()),
        };
        let generation = link
            .file_name()
            .and_then(|s| s.to_str())
            .ok_or("invalid bottle link")?;
        component(generation)?;
        if link != Path::new("../pkg").join(&name).join(generation) {
            return Err(format!("unexpected active link for {name}").into());
        }
        let directory = prefix.join("pkg").join(&name).join(generation);
        let record: BottleReceipt = receipt(&directory.join(".irnbru-receipt.json"))?;
        let identity: BottleIdentity = serde_json::from_str(&record.identity)?;
        if identity.name != name {
            return Err(format!("receipt name differs from active link for {name}").into());
        }
        component(&identity.version)?;
        let display_name = if identity.recipe.as_deref() == Some("go-tool-v1") {
            let path = identity.bottle_url.as_deref()
                .and_then(|url| url.strip_prefix(crate::go::PACKAGE_INDEX))
                .filter(|path| crate::go::package_path(path) && crate::go::store_name(path) == name)
                .ok_or("invalid Go package receipt")?;
            format!("go/{path}")
        } else if identity.recipe.as_deref() == Some("cargo-tool-v1") {
            let krate = name.strip_prefix("cargo.").filter(|n| crate::cargo_tool::crate_name(n))
                .ok_or("invalid Cargo package receipt")?;
            format!("cargo/{krate}")
        } else {
            crate::tap::homebrew::qualified(&name).unwrap_or(name)
        };
        rows.push((display_name, identity.version, directory.display().to_string()));
    }
    rows.sort_unstable_by(|a, b| a.0.cmp(&b.0));

    for command in [
        "gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "supabase",
        "railway", "keyring",
    ] {
        let bin = prefix.join("bin").join(command);
        let link = match fs::read_link(&bin) {
            Ok(link) => link,
            Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::InvalidInput) => continue,
            Err(e) => return Err(e.into()),
        };
        let package = if command == "aws" { "awscli" } else { command };
        let Ok(relative) = link.strip_prefix(Path::new("../pkg").join(package)) else {
            continue;
        };
        let Some(generation) = relative.iter().next().and_then(|s| s.to_str()) else {
            continue;
        };
        if generation.len() != 64
            || !generation
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        {
            continue;
        }
        let executable = match command {
            "gh" => "gh".to_owned(),
            "aws" => "bin/aws".to_owned(),
            _ => format!(
                "{}{}.app/Contents/MacOS/{command}",
                command[..1].to_ascii_uppercase(),
                &command[1..]
            ),
        };
        if relative != Path::new(generation).join(executable) {
            continue;
        }
        let path = prefix
            .join("pkg")
            .join(package)
            .join(generation)
            .join("receipt.json");
        let version = match command {
            "gh" => receipt::<GitHubReceipt>(&path)?.catalog.version,
            "aws" => {
                let manifest = STANDARD.decode(receipt::<AwsReceipt>(&path)?.manifest)?;
                serde_json::from_slice::<Version>(&manifest)?.version
            }
            _ => receipt::<Version>(&path)?.version,
        };
        component(&version)?;
        let version = if command == "aws" { format!("{version}-irnbru.1") } else { version };
        rows.push((super::managed_package_name(command).into(), version, bin.display().to_string()));
    }
    rows.sort_unstable_by(|a, b| a.0.cmp(&b.0));
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn lists_only_active_generations_using_the_installed_version() {
        let root = tempfile::tempdir().unwrap();
        let prefix = root.path();
        let old_bottle = "a".repeat(64);
        let active = "b".repeat(64);
        let bottle = prefix.join("pkg/example").join(&old_bottle);
        let aws = prefix.join("pkg/awscli").join(&active);
        let gh = prefix.join("pkg/gh").join(&active);
        let go_path = "example.com/Tool/cmd/demo";
        let go_name = crate::go::store_name(go_path);
        let go = prefix.join("pkg").join(&go_name).join(&active);
        let tap = "formula.example.tap.tool@1.2";
        let tap_dir = prefix.join("pkg").join(tap).join("1.2.3");
        for dir in [
            prefix.join("bin"),
            prefix.join("opt"),
            bottle.clone(),
            aws.clone(),
            gh.clone(),
            go.clone(),
            tap_dir.clone(),
            prefix.join("pkg/example/2.0"),
            prefix.join("pkg/gh").join("c".repeat(64)),
        ] {
            fs::create_dir_all(dir).unwrap();
        }
        fs::write(
            bottle.join(".irnbru-receipt.json"),
            r#"{"identity":"{\"name\":\"example\",\"version\":\"1.0\"}"}"#,
        )
        .unwrap();
        fs::write(gh.join("receipt.json"), r#"{"catalog":{"version":"v3.0"}}"#).unwrap();
        fs::write(
            tap_dir.join(".irnbru-receipt.json"),
            r#"{"identity":"{\"name\":\"formula.example.tap.tool@1.2\",\"version\":\"1.2.3\",\"recipe\":\"homebrew-formula-v1\"}"}"#,
        )
        .unwrap();
        symlink(format!("../pkg/{tap}/1.2.3"), prefix.join("opt").join(tap)).unwrap();
        let manifest = STANDARD.encode(br#"{"version":"2.43.6"}"#);
        fs::write(aws.join("receipt.json"), serde_json::json!({"manifest": manifest}).to_string()).unwrap();
        let identity = serde_json::json!({
            "name": go_name, "version": "v1.2.3", "recipe": "go-tool-v1",
            "bottle_url": format!("{}{go_path}", crate::go::PACKAGE_INDEX),
        });
        fs::write(go.join(".irnbru-receipt.json"), serde_json::to_vec(&serde_json::json!({
            "identity": identity.to_string(),
        })).unwrap()).unwrap();
        symlink(format!("../pkg/{go_name}/{active}"), prefix.join("opt").join(go_name)).unwrap();
        symlink(
            format!("../pkg/example/{old_bottle}"),
            prefix.join("opt/example"),
        )
        .unwrap();
        symlink(format!("../pkg/gh/{active}/gh"), prefix.join("bin/gh")).unwrap();
        symlink(format!("../pkg/awscli/{active}/bin/aws"), prefix.join("bin/aws")).unwrap();
        assert_eq!(
            rows(prefix).unwrap(),
            vec![
                ("awscli".into(), "2.43.6-irnbru.1".into(), prefix.join("bin/aws").display().to_string()),
                ("example".into(), "1.0".into(), bottle.display().to_string()),
                ("example/tap/tool@1.2".into(), "1.2.3".into(), tap_dir.display().to_string()),
                (
                    "gh".into(),
                    "v3.0".into(),
                    prefix.join("bin/gh").display().to_string()
                ),
                (format!("go/{go_path}"), "v1.2.3".into(), go.display().to_string()),
            ]
        );
    }
}
