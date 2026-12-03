//! First enrolled tap. Both the source and its revision travel in the signed worker.
use crate::{
    Result,
    catalog::{Package, PackageSource},
};
use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Write},
    os::unix::fs::PermissionsExt,
    path::Path,
    process::{Command, Stdio},
    sync::OnceLock,
};

pub const QUALIFIED: &str = "hashicorp/tap/terraform";
pub const STORE: &str = "tap.hashicorp.terraform";
pub const REVISION: &str = "2ff7b5689710d69253c25f3a8d81abf68e37ec7f";
const FORMULA: &str = include_str!("terraform.rb");
static MODEL: OnceLock<Value> = OnceLock::new();

pub fn store_name(name: &str) -> &str {
    if name == QUALIFIED { STORE } else { name }
}

// Before entering the download sandbox, evaluate only the embedded revision in
// a separate, read-only sandbox. Ruby has no approval channel, archive or keg.
pub fn resolve() -> Result<&'static Value> {
    if let Some(model) = MODEL.get() {
        return Ok(model);
    }
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        return Err("Terraform tap support requires Apple Silicon".into());
    }
    let mut child = Command::new("/usr/bin/sandbox-exec")
        .args([
            "-p",
            include_str!("resolve.sb"),
            "/usr/bin/ruby",
            "--disable-gems",
            "-e",
            include_str!("resolve.rb"),
        ])
        .env_clear()
        .env("HOME", "/var/empty")
        .current_dir("/")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .take()
        .ok_or("missing Ruby input")?
        .write_all(FORMULA.as_bytes())?;
    let out = child.wait_with_output()?;
    if !out.status.success() {
        return Err(format!(
            "Terraform formula evaluation failed: {}",
            String::from_utf8_lossy(&out.stderr)
        )
        .into());
    }
    let mut model: Value = serde_json::from_slice(&out.stdout)?;
    model["commit"] = REVISION.into();
    model["formula_sha256"] = {
        use sha2::{Digest, Sha256};
        hex(&Sha256::digest(FORMULA.as_bytes()))
    }
    .into();
    let _ = MODEL.set(model);
    Ok(MODEL.get().unwrap())
}

pub fn package() -> std::result::Result<Package, String> {
    let model = resolve().map_err(|e| e.to_string())?;
    let version = model["version"]
        .as_str()
        .ok_or("missing Terraform version")?;
    let url = format!(
        "https://releases.hashicorp.com/terraform/{version}/terraform_{version}_darwin_arm64.zip"
    );
    let sha = model["sha256"]
        .as_str()
        .ok_or("missing Terraform checksum")?;
    if !version
        .split('.')
        .all(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()))
        || model["url"] != url
        || sha.len() != 64
        || !sha.bytes().all(|b| b.is_ascii_hexdigit())
        || model["dependencies"] != json!([])
        || model["conflicts"] != json!(["terraform"])
    {
        return Err("unsupported Terraform release requirements".into());
    }
    let formula = serde_json::from_value(json!({"name":STORE,"versions":{"stable":version},
        "dependencies":[],"bottle":{"stable":{"files":{}}}}))
    .map_err(|e| e.to_string())?;
    Ok(Package {
        formula,
        metadata: model.clone(),
        source: PackageSource::Terraform(zb_core::SelectedBottle {
            url,
            sha256: sha.into(),
            tag: format!("tap-{REVISION}"),
            cellar: None,
        }),
    })
}

pub async fn prepare(package: &Package, staged: &Path) -> Result<()> {
    let archive = package.archive()?;
    let client = reqwest::Client::builder()
        .https_only(true)
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(std::time::Duration::from_secs(120))
        .build()?;
    let mut response = client.get(archive.url).send().await?.error_for_status()?;
    let mut zip_file = tempfile::tempfile_in(staged.parent().ok_or("missing job directory")?)?;
    use sha2::{Digest, Sha256};
    let mut digest = Sha256::new();
    let mut size = 0;
    while let Some(chunk) = response.chunk().await? {
        size += chunk.len();
        if size > 128 * 1024 * 1024 {
            return Err("Terraform download exceeds size limit".into());
        }
        digest.update(&chunk);
        zip_file.write_all(&chunk)?;
    }
    if hex(&digest.finalize()) != archive.sha256 {
        return Err("Terraform archive checksum mismatch".into());
    }
    let mut archive = zip::ZipArchive::new(zip_file)?;
    fs::create_dir(staged)?;
    let mut paths = std::collections::BTreeSet::new();
    for op in package.metadata["operations"]
        .as_array()
        .ok_or("missing Terraform install method")?
    {
        let to = op["to"].as_str().ok_or("invalid install destination")?;
        if !paths.insert(to) {
            return Err("duplicate Terraform install destination".into());
        }
        match to {
            "bin/terraform" if op["copy"] == "terraform" => {
                let member = archive.by_name("terraform")?;
                if !member.is_file() || member.size() > 512 * 1024 * 1024 {
                    return Err("invalid Terraform binary".into());
                }
                let size = member.size();
                fs::create_dir(staged.join("bin"))?;
                let mut file = fs::File::create_new(staged.join(to))?;
                if std::io::copy(&mut member.take(size + 1), &mut file)? != size {
                    return Err("Terraform binary size mismatch".into());
                }
                file.set_permissions(fs::Permissions::from_mode(0o755))?;
            }
            "etc/bash_completion.d/terraform"
            | "share/zsh/site-functions/_terraform"
            | "share/fish/vendor_completions.d/terraform.fish" => {
                let contents = op["write"]
                    .as_str()
                    .ok_or("unsupported completion operation")?;
                let path = staged.join(to);
                fs::create_dir_all(path.parent().unwrap())?;
                fs::File::create_new(path)?.write_all(contents.as_bytes())?;
            }
            _ => return Err(format!("unsupported Terraform install operation: {to}").into()),
        }
    }
    if paths.len() != 4 {
        return Err("incomplete Terraform install method".into());
    }
    Ok(())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
