//! One reviewed snapshot per resolution, shared by concurrent dependency lookups.
use super::*;
use std::io::Read;
use std::sync::{Arc, OnceLock};

static VERIFIED: OnceLock<Arc<Snapshot>> = OnceLock::new();

unsafe extern "C" {
    fn bru_verify_catalog(bytes: *const u8, size: usize, output: *mut u8, capacity: usize)
    -> usize;
}

fn verify(cms: &[u8]) -> Result<Snapshot, String> {
    let mut output = vec![0; MAX_METADATA_BYTES];
    let size =
        unsafe { bru_verify_catalog(cms.as_ptr(), cms.len(), output.as_mut_ptr(), output.len()) };
    if !(1..=output.len()).contains(&size) {
        return Err("Invalid or expired IrnBru catalog signature. Refresh the menu helper.".into());
    }
    #[derive(serde::Deserialize)]
    struct Envelope {
        pins: BTreeMap<String, Value>,
    }
    let envelope: Envelope = serde_json::from_slice(&output[..size]).map_err(|e| e.to_string())?;
    Snapshot::checked(envelope.pins)
}

pub fn receive_catalog(mut reader: impl Read) -> crate::Result<()> {
    let mut length = [0; 4];
    reader.read_exact(&mut length)?;
    let size = u32::from_be_bytes(length) as usize;
    if !(1..=MAX_METADATA_BYTES).contains(&size) {
        return Err("Invalid catalog size".into());
    }
    let mut bytes = vec![0; size];
    reader.read_exact(&mut bytes)?;
    VERIFIED
        .set(Arc::new(verify(&bytes)?))
        .map_err(|_| "Catalog already set")?;
    Ok(())
}

/// Developer-only replay and package planning tools have no menu helper session.
pub fn use_checkout_catalog() -> crate::Result<()> {
    let path = "Native/bru/preparation/core-post-install/pins.cms";
    let bytes = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    VERIFIED
        .set(Arc::new(verify(&bytes)?))
        .map_err(|_| "Catalog already set")?;
    Ok(())
}

pub(super) struct Pins(Option<Arc<Snapshot>>);

impl Pins {
    pub(super) fn current() -> Self {
        Self(VERIFIED.get().cloned())
    }
    #[cfg(test)]
    pub(super) fn fixture() -> Self {
        Self(Some(Arc::new(fixture().clone())))
    }
    pub(super) fn get(&self) -> Result<&Snapshot, String> {
        self.0
            .as_deref()
            .ok_or_else(|| "Missing signed IrnBru catalog".into())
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
        Self::checked(entries)
    }

    fn checked(entries: BTreeMap<String, Value>) -> Result<Self, String> {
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
        let mut updated = fixture().entries["ca-certificates"].clone();
        updated["versions"]["stable"] = "2099-01-01".into();
        updated["aliases"] = serde_json::json!(["certs"]);
        let digest = "a".repeat(64);
        let bottle = &mut updated["bottle"]["stable"]["files"]["all"];
        bottle["sha256"] = digest.clone().into();
        bottle["url"] =
            format!("https://ghcr.io/v2/homebrew/core/ca-certificates/blobs/sha256:{digest}")
                .into();
        catalog.pins = Pins(Some(Arc::new(
            Snapshot::checked(BTreeMap::from([(
                "ca-certificates".into(),
                updated.clone(),
            )]))
            .unwrap(),
        )));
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
        let mut catalog = Catalog::for_update_test(server.uri());
        catalog.pins = Pins(None);
        assert!(catalog.fetch("gcc").await.is_err());
        assert!(catalog.fetch_for_update("gcc").await.is_err());
        assert!(server.received_requests().await.unwrap().is_empty());
        assert!(Snapshot::parse("{}").is_err());
        assert!(Snapshot::parse(r#"{"gcc":{"name":"other","tap":"homebrew/core"}}"#).is_err());
        let mut signed = std::fs::read("preparation/core-post-install/pins.cms").unwrap();
        assert_eq!(verify(&signed).unwrap().entries, fixture().entries);
        signed[1024] ^= 1;
        assert!(verify(&signed).is_err());
        assert!(verify(b"{}").is_err());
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
