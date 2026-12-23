// npm runs as the isolated preparation account. The installer reviews the
// finished tree, including transitive dependencies and exported command paths.
use super::{Identity, Result, hash, manifest};
use serde::Deserialize;
use std::{fs, path::Path, process::{Command, Stdio}};

#[derive(Deserialize)]
pub(super) struct Request {
    name: String,
    spec: String,
}

pub(super) fn prepare(request: Request, names: &[String], output: &Path) -> Result<()> {
    let name = format!("npm.{}", request.name.replace('/', "+"));
    if names != [name.as_str()] { return Err("npm request identity mismatch".into()); }
    let work = output.parent().ok_or("missing npm workspace")?;
    let stage = work.join("npm-prefix");
    let node = Path::new("/opt/bru/opt/node/bin/node").canonicalize()?;
    let bootstrap = concat!(include_str!("../../../bru-types/src/npm-selection.cjs"), "\nrunNpm(process.argv[1], process.argv.slice(2))");
    let cutoff = (chrono::Utc::now() - chrono::TimeDelta::hours(24)).to_rfc3339();
    let status = Command::new(&node)
        .args(["--jitless", "--input-type=commonjs", "-e", bootstrap, "--", "npm", "install", "--global",
            "--before", &cutoff, "--ignore-scripts", "--engine-strict", "--no-audit", "--no-fund", "--prefix"])
        .arg(&stage).arg("--").arg(&request.spec)
        .env_clear().env("OPENSSL_CONF", "/dev/null").env("HOME", work).env("TMPDIR", work).env("PATH", "/opt/bru/bin:/usr/bin:/bin")
        .env("npm_config_registry", "https://registry.npmjs.org")
        .env("npm_config_cafile", "/opt/bru/etc/ca-certificates/cert.pem")
        .env("npm_config_userconfig", "/dev/null").env("npm_config_globalconfig", work.join("global.npmrc"))
        .current_dir(work).stdin(Stdio::null()).status()?;
    if !status.success() { return Err("npm could not prepare the requested package".into()); }

    let module = Path::new("lib/node_modules").join(&request.name);
    let package: serde_json::Value = serde_json::from_slice(&fs::read(stage.join(&module).join("package.json"))?)?;
    if package["name"] != request.name { return Err("npm installed a different package".into()); }
    let version = package["version"].as_str().ok_or("missing npm package version")?;
    let tree = work.join("distribution");
    fs::create_dir_all(tree.join(&module).parent().ok_or("missing npm package parent")?)?;
    fs::rename(stage.join(&module), tree.join(&module))?;
    if stage.join("bin").is_dir() { fs::rename(stage.join("bin"), tree.join("bin"))?; }
    let mut prepared = manifest(&tree, "{}")?;
    let digest = hash(&serde_json::to_vec(&prepared.entries)?);
    prepared.identity = serde_json::to_string(&Identity {
        recipe: "npm-global-v1".into(), name: name.clone(), version: version.into(),
        bottle_url: format!("https://registry.npmjs.org/{}", request.name), bottle_tag: "npm".into(),
        bottle_digest: digest.clone(), version_scheme: None, metadata_digest: hash(&serde_json::to_vec(&package)?),
        preparation_digest: Some(digest), dependencies: vec![], preparation_notices: vec!["Public npm registry. Package lifecycle scripts were disabled during preparation.".into()],
        formula_review: None, service: None, tap_metadata: None, tap_conflicts: vec![], cask_binaries: None, keg_only: false,
        postgresql_links: None,
    })?;
    let generation = hash(prepared.identity.as_bytes());
    let rack = output.join("pkg").join(&name);
    fs::create_dir_all(&rack)?;
    fs::rename(tree, rack.join(&generation))?;
    fs::write(rack.join(format!("{generation}.json")), serde_json::to_vec(&prepared)?)?;
    fs::write(output.join("plan.json"), serde_json::to_vec(&serde_json::json!({
        "format":1, "requested":names, "generations":{name:generation}
    }))?)?;
    Ok(())
}
