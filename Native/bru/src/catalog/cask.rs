use super::{Package, PackageSource, component};
use serde_json::{Value, json};
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BinaryCask {
    pub archive: zb_core::SelectedBottle,
    pub binaries: BTreeMap<String, String>,
    pub notices: Vec<String>,
}

// IrnBru's deployment target is Apple Silicon on macOS 27. Unknown future
// platform variations need an explicit mapping before selecting an archive.
pub fn host_platform() -> Result<&'static str, String> {
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    {
        let mut buf = [0u8; 64];
        let mut len = buf.len();
        if unsafe {
            libc::sysctlbyname(
                c"kern.osproductversion".as_ptr(),
                buf.as_mut_ptr().cast(),
                &mut len,
                std::ptr::null_mut(),
                0,
            )
        } == 0
            && buf.starts_with(b"27.")
        {
            return Ok("arm64_golden_gate");
        }
    }
    Err("unsupported host platform for binary casks".into())
}

pub fn parse(name: &str, mut data: Value, platform: &str) -> Result<Package, String> {
    if data["token"] != name || data["tap"] != "homebrew/cask" {
        return Err("unexpected Homebrew cask identity".into());
    }
    if !data["supported_platforms"]
        .as_array()
        .is_some_and(|p| p.iter().any(|v| v == platform))
    {
        return Err(format!("{name}: cask does not support {platform}"));
    }
    if let Some(changes) = data["variations"].get(platform).cloned() {
        for (key, value) in changes
            .as_object()
            .ok_or("invalid cask platform variation")?
        {
            data[key] = value.clone();
        }
    }
    let version = data["version"].as_str().ok_or("missing cask version")?;
    component(version)?;
    if version == "latest"
        || data["disabled"] != false
        || data["ruby_source_required"] == true
        || data["token"] != name
        || data["tap"] != "homebrew/cask"
        || !data["depends_on"].as_object().is_some_and(|v| v.is_empty())
        || !data["container"].is_null()
        || !data["conflicts_with"].is_null()
        || !(data["rename"].is_null() || data["rename"].as_array().is_some_and(Vec::is_empty))
        || !data["url_specs"].as_object().is_some_and(|v| v.is_empty())
    {
        return Err(format!("{name}: unsupported cask requirements"));
    }
    let url = data["url"].as_str().ok_or("missing cask URL")?;
    let parsed = reqwest::Url::parse(url).map_err(|e| e.to_string())?;
    let sha = data["sha256"].as_str().ok_or("missing cask SHA-256")?;
    if parsed.scheme() != "https"
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.host_str().is_none()
        || !parsed.path().ends_with(".tar.gz")
        || sha.len() != 64
        || !sha.bytes().all(|c| c.is_ascii_hexdigit())
    {
        return Err(format!(
            "{name}: expected a SHA-256-pinned HTTPS tar.gz archive"
        ));
    }
    let mut binaries = BTreeMap::new();
    let mut notices = Vec::new();
    for artifact in data["artifacts"]
        .as_array()
        .ok_or("missing cask artifacts")?
    {
        let fields = artifact.as_object().ok_or("invalid cask artifact")?;
        if let Some(args) = fields.get("binary") {
            if fields.keys().any(|k| k != "binary" && k != "target") {
                return Err("unknown binary artifact field".into());
            }
            let args = args.as_array().ok_or("invalid binary artifact")?;
            let [source] = args.as_slice() else {
                return Err("unsupported binary arguments".into());
            };
            let source = source.as_str().ok_or("invalid binary path")?;
            for part in source.split('/') {
                component(part)?;
            }
            let target = match fields.get("target") {
                None => source.rsplit('/').next().unwrap(),
                Some(v) => v
                    .as_str()
                    .and_then(|s| s.strip_prefix("$HOMEBREW_PREFIX/bin/"))
                    .ok_or("unsupported binary destination")?,
            };
            super::policy::core_name(target)?;
            if binaries
                .insert(target.to_owned(), source.to_owned())
                .is_some()
            {
                return Err("duplicate binary destination".into());
            }
        } else if fields.len() == 1 && fields.contains_key("generate_completions_from_executable") {
            notices.push("Shell completions skipped.".into());
        } else if fields.len() == 1 && fields.contains_key("zap") {
            notices.push("User data is preserved on removal.".into());
        } else {
            return Err(format!(
                "{name}: unsupported cask artifact {}",
                fields.keys().cloned().collect::<Vec<_>>().join(", ")
            ));
        }
    }
    if binaries.is_empty() {
        return Err("cask declares no binaries".into());
    }
    let archive = zb_core::SelectedBottle {
        tag: platform.into(),
        url: url.into(),
        sha256: sha.into(),
        cellar: None,
    };
    let formula = serde_json::from_value(
        json!({"name":name,"versions":{"stable":version},"dependencies":[],
        "bottle":{"stable":{"files":{}}}}),
    )
    .map_err(|e| e.to_string())?;
    Ok(Package {
        formula,
        metadata: data,
        source: PackageSource::Cask(BinaryCask {
            archive,
            binaries,
            notices,
        }),
    })
}
