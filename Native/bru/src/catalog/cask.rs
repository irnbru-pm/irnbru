use super::{Package, PackageSource, component};
use serde_json::{Value, json};
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BinaryCask {
    pub archive: zb_core::SelectedBottle,
    pub binaries: BTreeMap<String, String>,
    pub standalone: Option<String>,
    pub conflicts: Vec<String>,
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

pub fn platform_metadata(name: &str, mut data: Value, platform: &str) -> Result<Value, String> {
    if data["token"] != name || data["tap"] != "homebrew/cask" {
        return Err("unexpected Homebrew cask identity".into());
    }
    if !data["supported_platforms"]
        .as_array()
        .is_some_and(|p| p.iter().any(|v| v == platform))
    {
        return Err(format!("{name}: cask does not support {platform}"));
    }
    if !data["variations"].is_null() && !data["variations"].is_object() {
        return Err("invalid cask platform variations".into());
    }
    if let Some(changes) = data["variations"].get(platform).cloned() {
        for (key, value) in changes
            .as_object()
            .ok_or("invalid cask platform variation")?
        {
            data[key] = value.clone();
        }
    }
    if data["token"] != name || data["tap"] != "homebrew/cask" {
        return Err("unexpected Homebrew cask variation identity".into());
    }
    Ok(data)
}

pub fn parse(name: &str, data: Value, platform: &str) -> Result<Package, String> {
    let data = platform_metadata(name, data, platform)?;
    binary_package(name, data, platform, true)
}

pub(crate) fn binary_package(name: &str, data: Value, platform: &str, official: bool) -> Result<Package, String> {
    let version = data["version"].as_str().ok_or("missing cask version")?;
    component(version)?;
    if version == "latest"
        || data["disabled"] != false
        || data["ruby_source_required"] == true
        || !data["depends_on"].as_object().is_some_and(|v| v.is_empty())
        || !data["container"].is_null()
        || (!official && !data["conflicts_with"].is_null())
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
        || sha.len() != 64
        || !sha.bytes().all(|c| c.is_ascii_hexdigit())
    {
        return Err(format!(
            "{name}: expected a SHA-256-pinned HTTPS download"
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
    let standalone = if parsed.path().ends_with(".tar.gz") {
        None
    } else {
        let source = parsed.path().rsplit('/').next().unwrap();
        if !official || binaries.len() != 1 || binaries.values().next().unwrap() != source
            || source.contains('.')
        {
            return Err(format!("{name}: unsupported cask download"));
        }
        Some(source.to_owned())
    };
    let mut conflicts = Vec::new();
    if !data["conflicts_with"].is_null() {
        let fields = data["conflicts_with"].as_object().ok_or("invalid cask conflicts")?;
        let tokens = fields.get("cask").and_then(Value::as_array)
            .filter(|v| fields.len() == 1 && v.len() <= 32)
            .ok_or("unsupported cask conflicts")?;
        for token in tokens {
            let other = token.as_str().ok_or("invalid cask conflict")?;
            super::policy::core_name(other)?;
            if other.len() > 128 || other == name || conflicts.iter().any(|v| v == other) {
                return Err("invalid cask conflict".into());
            }
            conflicts.push(other.to_owned());
        }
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
            standalone,
            conflicts,
            binaries,
            notices,
        }),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Catalog;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};

    fn codex() -> Value {
        json!({"tap":"homebrew/cask","token":"codex","version":"1.0","disabled":false,
            "depends_on":{},"url_specs":{},"url":"https://example.org/codex.tar.gz",
            "sha256":"a".repeat(64),"supported_platforms":["arm64_golden_gate"],
            "artifacts":[{"binary":["bin/codex"],"target":"$HOMEBREW_PREFIX/bin/codex"},
                {"generate_completions_from_executable":["bin/codex","completion"]},
                {"zap":[{"rmdir":"~/.codex"}]}]})
    }

    #[cfg(feature = "integrated")]
    #[tokio::test]
    async fn codex_install_and_pinned_upgrade_rejecting_a_new_install_hook() {
        let server = MockServer::start().await;
        let catalog = Catalog::for_update_test(server.uri());
        let names = vec!["codex".to_owned()];
        Mock::given(path("/cask/codex.json"))
            .respond_with(ResponseTemplate::new(200).set_body_json(codex()))
            .mount(&server)
            .await;
        let installed = catalog.resolve(&names).await.unwrap();
        let PackageSource::Cask(candidate) = &installed[0].source else {
            panic!("expected a cask")
        };
        assert_eq!(
            candidate.binaries,
            BTreeMap::from([("codex".into(), "bin/codex".into())])
        );
        assert_eq!(candidate.notices.len(), 2);

        server.reset().await;
        let mut upgrade = codex();
        upgrade["version"] = json!("2.0");
        upgrade["artifacts"]
            .as_array_mut()
            .unwrap()
            .push(json!({"postflight":null}));
        Mock::given(path("/cask/codex.json"))
            .respond_with(ResponseTemplate::new(200).set_body_json(upgrade))
            .expect(2)
            .mount(&server)
            .await;
        Mock::given(path("/codex.json"))
            .respond_with(ResponseTemplate::new(500))
            .expect(0)
            .mount(&server)
            .await;
        let pins = BTreeMap::from([("codex".into(), "homebrew/cask".into())]);
        assert_eq!(catalog.cask_for_update("codex").await.unwrap().0, "2.0");
        let job = tempfile::tempdir().unwrap();
        let output = job.path().join("output");
        let error = crate::preparation::prepare_using(&catalog, &names, &pins, &BTreeMap::new(), &output, &mut Default::default())
            .await
            .unwrap_err()
            .to_string();
        assert!(
            !output.exists(),
            "rejected upgrade produced a publishable tree"
        );
        assert!(
            error.contains("codex: unsupported cask artifact postflight"),
            "{error}"
        );
    }

    #[test]
    fn applies_platform_variation_before_checking_eligibility() {
        let mut data = codex();
        data["variations"] = json!({"arm64_golden_gate":{"sha256":"b".repeat(64),
            "artifacts":[{"binary":["tools/agent"],"target":"$HOMEBREW_PREFIX/bin/example"}]}});
        let candidate = parse("codex", data.clone(), "arm64_golden_gate").unwrap();
        let PackageSource::Cask(cask) = candidate.source else {
            panic!()
        };
        assert_eq!(cask.archive.sha256, "b".repeat(64));
        assert_eq!(cask.binaries["example"], "tools/agent");
        assert!(parse("codex", data, "arm64_tahoe").is_err());
    }

    #[test]
    fn claude_code_uses_a_single_pinned_executable_and_declares_a_conflict() {
        let mut data = codex();
        data["token"] = json!("claude-code");
        data["url"] = json!("https://example.org/darwin-arm64/claude");
        data["artifacts"] = json!([{"binary":["claude"],"target":"$HOMEBREW_PREFIX/bin/claude"}]);
        data["conflicts_with"] = json!({"cask":["claude-code@latest"]});
        let resolve = |data| parse("claude-code", data, "arm64_golden_gate");
        let PackageSource::Cask(cask) = resolve(data.clone()).unwrap().source else { panic!() };
        assert_eq!(cask.standalone.as_deref(), Some("claude"));
        assert_eq!(cask.conflicts, ["claude-code@latest"]);
        for (field, value) in [
            ("url", json!("https://example.org/other")),
            ("sha256", json!("no_check")),
            ("artifacts", json!([{"binary":["claude"]},{"binary":["other"]}])),
            ("conflicts_with", json!({"formula":["other"]})),
            ("conflicts_with", json!({"cask":["../other"]})),
        ] {
            let mut invalid = data.clone();
            invalid[field] = value;
            assert!(resolve(invalid).is_err(), "{field}");
        }
    }

    #[test]
    fn rejects_unsupported_or_unsafe_declarations() {
        for (field, value) in [
            ("version", json!("latest")),
            ("sha256", json!("no_check")),
            ("depends_on", json!({"formula":["rg"]})),
            ("ruby_source_required", json!(true)),
            ("artifacts", json!([{"installer":["run"]}])),
            ("artifacts", json!([{"binary":["../tool"]}])),
            (
                "artifacts",
                json!([{"binary":["bin/tool"],"target":"$HOMEBREW_PREFIX/share/tool"}]),
            ),
            (
                "artifacts",
                json!([{"binary":["bin/tool"],"preflight":null}]),
            ),
        ] {
            let mut data = codex();
            data[field] = value;
            assert!(
                parse("codex", data, "arm64_golden_gate").is_err(),
                "{field}"
            );
        }
    }
}
