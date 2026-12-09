//! A reviewed snapshot supplies both the recipe and the archive identity.
use std::sync::OnceLock;

use super::*;

pub(super) fn entries() -> &'static BTreeMap<String, Value> {
    static ENTRIES: OnceLock<BTreeMap<String, Value>> = OnceLock::new();
    ENTRIES.get_or_init(|| {
        serde_json::from_str(include_str!(
            "../../preparation/core-post-install/pins.json"
        ))
        .expect("committed core post-install pins must contain a formula map")
    })
}

pub(super) fn find(name: &str) -> Result<Option<Package>, String> {
    let entries = entries();
    let metadata = entries.get(name).or_else(|| {
        entries.values().find(|metadata| {
            ["aliases", "oldnames"].iter().any(|field| {
                metadata[field]
                    .as_array()
                    .is_some_and(|names| names.iter().any(|alias| alias == name))
            })
        })
    });
    metadata.cloned().map(parse_metadata).transpose()
}

pub(super) fn resolve(metadata: Value) -> Result<Package, String> {
    if metadata["tap"] == "homebrew/core"
        && let Some(name) = metadata["name"].as_str()
        && let Some(pinned) = find(name)?
    {
        return Ok(pinned);
    }
    parse_metadata(metadata)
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
        let catalog = Catalog::for_update_test(server.uri());
        let reviewed = find("ca-certificates").unwrap().unwrap();
        let mut consumer = reviewed.metadata.clone();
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
        assert_eq!(
            catalog
                .fetch_for_update("ca-certificates")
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

    #[test]
    fn each_committed_pin_has_a_source_revision_and_one_reviewed_target_bottle() {
        for (name, metadata) in entries() {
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
            assert!(find(name).unwrap().unwrap().archive().is_ok(), "{name}");
        }
    }

    #[test]
    fn live_metadata_cannot_replace_a_committed_reviewed_recipe() {
        let reviewed = entries()["ca-certificates"].clone();
        let mut live = reviewed.clone();
        live["versions"]["stable"] = "9999-01-01".into();
        live["post_install_steps"] = serde_json::json!([]);
        assert_eq!(resolve(live).unwrap().metadata, reviewed);
    }
}
