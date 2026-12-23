//! One reviewed snapshot per resolution, shared by concurrent dependency lookups.
use super::*;
use tokio::sync::OnceCell;

const URL: &str = "https://raw.githubusercontent.com/irnbru-pm/irnbru/main/Native/bru/preparation/core-post-install/pins.json";

pub(super) struct Pins {
    url: String,
    snapshot: OnceCell<Result<Snapshot, String>>,
}

impl Pins {
    pub(super) fn remote() -> Self {
        Self {
            url: URL.into(),
            snapshot: OnceCell::new(),
        }
    }

    #[cfg(test)]
    pub(super) fn fixture() -> Self {
        Self {
            url: String::new(),
            snapshot: OnceCell::new_with(Some(Ok(fixture().clone()))),
        }
    }

    pub(super) async fn get(&self, catalog: &Catalog) -> Result<&Snapshot, String> {
        self.snapshot
            .get_or_init(|| async {
                let body = catalog
                    .text(&self.url, MAX_METADATA_BYTES)
                    .await?
                    .ok_or("reviewed core catalog not found")?;
                Snapshot::parse(&body)
            })
            .await
            .as_ref()
            .map_err(|e| format!("cannot load reviewed Homebrew formulae: {e}"))
    }
}

#[derive(Clone)]
pub(super) struct Snapshot {
    pub(super) entries: BTreeMap<String, Value>,
}

impl Snapshot {
    pub(super) fn parse(body: &str) -> Result<Self, String> {
        let entries: BTreeMap<String, Value> =
            serde_json::from_str(body).map_err(|e| e.to_string())?;
        if entries.is_empty() {
            return Err("empty reviewed catalog".into());
        }
        for (name, metadata) in &entries {
            policy::core_name(name)?;
            if metadata["name"] != name.as_str() || metadata["tap"] != "homebrew/core" {
                return Err(format!("invalid reviewed formula identity for {name}"));
            }
        }
        Ok(Self { entries })
    }

    pub(super) fn find(&self, name: &str) -> Result<Option<Package>, String> {
        let entries = &self.entries;
        let metadata = entries.get(name).or_else(|| {
            entries.values().find(|metadata| {
                ["aliases", "oldnames"].iter().any(|field| {
                    metadata[field]
                        .as_array()
                        .is_some_and(|names| names.iter().any(|alias| alias == name))
                })
            })
        });
        metadata
            .cloned()
            .map(|metadata| {
                let mut package = parse_metadata(metadata)?;
                package.reviewed_core_pin = true;
                Ok(package)
            })
            .transpose()
    }

    pub(super) fn resolve(&self, metadata: Value) -> Result<Package, String> {
        if metadata["tap"] == "homebrew/core"
            && let Some(name) = metadata["name"].as_str()
            && let Some(pinned) = self.find(name)?
        {
            return Ok(pinned);
        }
        parse_metadata(metadata)
    }
}

#[cfg(test)]
pub(super) fn fixture() -> &'static Snapshot {
    static ENTRIES: std::sync::OnceLock<Snapshot> = std::sync::OnceLock::new();
    ENTRIES.get_or_init(|| {
        Snapshot::parse(
            &std::fs::read_to_string("preparation/core-post-install/pins.json").unwrap(),
        )
        .unwrap()
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{
        Mock, MockServer, ResponseTemplate,
        matchers::{method, path},
    };

    #[tokio::test]
    async fn direct_upgrade_and_dependency_resolution_share_the_reviewed_bottle() {
        let server = MockServer::start().await;
        let mut catalog = Catalog::for_update_test(server.uri());
        catalog.pins = Pins {
            url: format!("{}/pins.json", server.uri()),
            snapshot: OnceCell::new(),
        };
        let mut updated = fixture().entries["ca-certificates"].clone();
        updated["versions"]["stable"] = "2099-01-01".into();
        updated["aliases"] = serde_json::json!(["certs"]);
        let digest = "a".repeat(64);
        let bottle = &mut updated["bottle"]["stable"]["files"]["all"];
        bottle["sha256"] = digest.clone().into();
        bottle["url"] =
            format!("https://ghcr.io/v2/homebrew/core/ca-certificates/blobs/sha256:{digest}")
                .into();
        Mock::given(path("/pins.json"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(serde_json::json!({"ca-certificates": updated})),
            )
            .expect(1)
            .mount(&server)
            .await;
        let (direct, upgrade) = tokio::join!(
            catalog.fetch("certs"),
            catalog.fetch_for_update("ca-certificates")
        );
        let reviewed = direct.unwrap();
        assert_eq!(reviewed.formula.versions.stable, "2099-01-01");
        assert_eq!(reviewed.archive().unwrap().sha256, digest);
        assert_eq!(upgrade.unwrap().metadata, updated);
        let mut consumer = reviewed.metadata.clone();
        consumer["aliases"] = serde_json::json!([]);
        consumer["name"] = "consumer".into();
        consumer["dependencies"] = serde_json::json!(["ca-certificates"]);
        consumer["post_install_steps"] = serde_json::json!([]);
        Mock::given(method("GET"))
            .and(path("/consumer.json"))
            .respond_with(ResponseTemplate::new(200).set_body_json(consumer))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(path("/ca-certificates.json"))
            .respond_with(ResponseTemplate::new(500))
            .expect(0)
            .mount(&server)
            .await;

        let expected = reviewed.archive().unwrap();
        assert_eq!(
            catalog
                .fetch("ca-certificates")
                .await
                .unwrap()
                .archive()
                .unwrap(),
            expected
        );
        let closure = catalog.resolve(&["consumer".into()]).await.unwrap();
        assert_eq!(closure[0].formula.name, "ca-certificates");
        assert_eq!(closure[0].archive().unwrap(), expected);
    }

    #[tokio::test]
    async fn missing_or_invalid_catalog_never_falls_back_to_unreviewed_metadata() {
        let server = MockServer::start().await;
        for (i, response) in [
            ResponseTemplate::new(404),
            ResponseTemplate::new(200).set_body_string("{}"),
            ResponseTemplate::new(200)
                .set_body_string(r#"{"gcc":{"name":"other","tap":"homebrew/core"}}"#),
        ]
        .into_iter()
        .enumerate()
        {
            Mock::given(path(format!("/pins-{i}")))
                .respond_with(response)
                .expect(1)
                .mount(&server)
                .await;
            let mut catalog = Catalog::for_update_test(server.uri());
            catalog.pins = Pins {
                url: format!("{}/pins-{i}", server.uri()),
                snapshot: OnceCell::new(),
            };
            assert!(
                catalog
                    .fetch("gcc")
                    .await
                    .unwrap_err()
                    .contains("cannot load reviewed")
            );
            assert!(catalog.fetch_for_update("gcc").await.is_err());
        }
        assert_eq!(server.received_requests().await.unwrap().len(), 3);
    }

    #[test]
    fn each_committed_pin_has_a_source_revision_and_one_reviewed_target_bottle() {
        for (name, metadata) in &fixture().entries {
            assert_eq!(metadata["name"], name.as_str());
            let valid_sha = |field: &Value, byte_length: usize| {
                field.as_str().is_some_and(|digest| {
                    digest.len() == byte_length * 2
                        && digest.bytes().all(|byte| byte.is_ascii_hexdigit())
                })
            };
            assert!(valid_sha(&metadata["tap_git_head"], 20), "{name}");
            assert!(
                valid_sha(&metadata["ruby_source_checksum"]["sha256"], 32),
                "{name}"
            );
            assert_eq!(
                metadata["bottle"]["stable"]["files"]
                    .as_object()
                    .unwrap()
                    .len(),
                1,
                "{name}"
            );
            #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
            assert!(
                fixture().find(name).unwrap().unwrap().archive().is_ok(),
                "{name}"
            );
        }
    }

    #[test]
    fn live_metadata_cannot_replace_a_committed_reviewed_recipe() {
        let reviewed = fixture().entries["ca-certificates"].clone();
        let mut live = reviewed.clone();
        live["versions"]["stable"] = "9999-01-01".into();
        live["post_install_steps"] = serde_json::json!([]);
        assert_eq!(fixture().resolve(live).unwrap().metadata, reviewed);
    }
}
