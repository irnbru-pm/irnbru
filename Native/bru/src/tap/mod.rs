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

pub const REVISION: &str = "2ff7b5689710d69253c25f3a8d81abf68e37ec7f";

pub struct TapFormula {
    pub qualified: &'static str,
    pub store: &'static str,
    name: &'static str,
    source: &'static str,
    model: OnceLock<Value>,
}

macro_rules! enroll {
    ($name:literal) => {
        TapFormula {
            qualified: concat!("hashicorp/tap/", $name),
            store: concat!("tap.hashicorp.", $name),
            name: $name,
            source: include_str!(concat!($name, ".rb")),
            model: OnceLock::new(),
        }
    };
}

static FORMULAE: [TapFormula; 3] = [
    enroll!("terraform"),
    enroll!("terraform-ls"),
    enroll!("packer"),
];

pub fn by_store(store: &str) -> Option<&'static TapFormula> {
    FORMULAE.iter().find(|formula| formula.store == store)
}

pub fn by_qualified(name: &str) -> Option<&'static TapFormula> {
    FORMULAE.iter().find(|formula| formula.qualified == name)
}

impl TapFormula {
    // Before entering the download sandbox, evaluate only the embedded revision in
    // a separate, read-only sandbox. Ruby has no approval channel, archive or keg.
    pub fn resolve(&'static self) -> Result<&'static Value> {
        if let Some(model) = self.model.get() {
            return Ok(model);
        }
        if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
            return Err("HashiCorp tap support requires Apple Silicon".into());
        }
        let mut child = Command::new("/usr/bin/sandbox-exec")
            .args([
                "-p",
                include_str!("resolve.sb"),
                "/usr/bin/ruby",
                "--disable-gems",
                "-e",
                include_str!("resolve.rb"),
                self.store,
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
            .write_all(self.source.as_bytes())?;
        let out = child.wait_with_output()?;
        if !out.status.success() {
            return Err(format!(
                "{} formula evaluation failed: {}",
                self.qualified,
                String::from_utf8_lossy(&out.stderr)
            )
            .into());
        }
        let mut model: Value = serde_json::from_slice(&out.stdout)?;
        model["commit"] = REVISION.into();
        model["formula_sha256"] = {
            use sha2::{Digest, Sha256};
            hex(&Sha256::digest(self.source.as_bytes()))
        }
        .into();
        let _ = self.model.set(model);
        Ok(self.model.get().unwrap())
    }

    pub fn package(&'static self) -> std::result::Result<Package, String> {
        let name = self.name;
        let model = self.resolve().map_err(|e| e.to_string())?;
        let version = model["version"].as_str().ok_or("missing tap version")?;
        let url = format!(
            "https://releases.hashicorp.com/{name}/{version}/{name}_{version}_darwin_arm64.zip"
        );
        let sha = model["sha256"].as_str().ok_or("missing tap checksum")?;
        if !version
            .split('.')
            .all(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()))
            || model["url"] != url
            || sha.len() != 64
            || !sha.bytes().all(|b| b.is_ascii_hexdigit())
            || model["dependencies"] != json!([])
            || model["conflicts"] != json!([name])
        {
            return Err("unsupported tap release requirements".into());
        }
        let formula =
            serde_json::from_value(json!({"name":self.store,"versions":{"stable":version},
        "dependencies":[],"bottle":{"stable":{"files":{}}}}))
            .map_err(|e| e.to_string())?;
        Ok(Package {
            formula,
            metadata: model.clone(),
            source: PackageSource::TapArchive(zb_core::SelectedBottle {
                url,
                sha256: sha.into(),
                tag: format!("tap-{REVISION}"),
                cellar: None,
            }),
        })
    }
}

pub async fn prepare(package: &Package, staged: &Path) -> Result<()> {
    let name = by_store(&package.formula.name)
        .ok_or("unknown enrolled tap formula")?
        .name;
    let binary = format!("bin/{name}");
    let completions = [
        format!("etc/bash_completion.d/{name}"),
        format!("share/zsh/site-functions/_{name}"),
        format!("share/fish/vendor_completions.d/{name}.fish"),
    ];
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
            return Err("tap download exceeds size limit".into());
        }
        digest.update(&chunk);
        zip_file.write_all(&chunk)?;
    }
    if hex(&digest.finalize()) != archive.sha256 {
        return Err("tap archive checksum mismatch".into());
    }
    let mut archive = zip::ZipArchive::new(zip_file)?;
    fs::create_dir(staged)?;
    let mut paths = std::collections::BTreeSet::new();
    for op in package.metadata["operations"]
        .as_array()
        .ok_or("missing tap install method")?
    {
        let to = op["to"].as_str().ok_or("invalid install destination")?;
        if !paths.insert(to) {
            return Err("duplicate tap install destination".into());
        }
        match to {
            _ if to == binary && op["copy"] == name => {
                let member = archive.by_name(name)?;
                if !member.is_file() || member.size() > 512 * 1024 * 1024 {
                    return Err("invalid tap binary".into());
                }
                let size = member.size();
                fs::create_dir(staged.join("bin"))?;
                let mut file = fs::File::create_new(staged.join(to))?;
                if std::io::copy(&mut member.take(size + 1), &mut file)? != size {
                    return Err("tap binary size mismatch".into());
                }
                file.set_permissions(fs::Permissions::from_mode(0o755))?;
            }
            _ if completions.iter().any(|path| path == to) => {
                let contents = op["write"]
                    .as_str()
                    .ok_or("unsupported completion operation")?;
                let path = staged.join(to);
                fs::create_dir_all(path.parent().unwrap())?;
                fs::File::create_new(path)?.write_all(contents.as_bytes())?;
            }
            _ => return Err(format!("unsupported tap install operation: {to}").into()),
        }
    }
    if !paths.contains(binary.as_str()) {
        return Err("incomplete tap install method".into());
    }
    Ok(())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
