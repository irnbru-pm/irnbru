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
    signed_snapshot(&output[..size])
}

// Keep compatible records in "pins" for workers that predate a script or
// recipe change. Each replacement is a complete pin in the same signed payload.
fn signed_snapshot(payload: &[u8]) -> Result<Snapshot, String> {
    #[derive(serde::Deserialize)]
    struct Envelope {
        pins: BTreeMap<String, Value>,
        #[serde(default, rename = "caCertificates")]
        ca_certificates: Option<Value>,
        #[serde(default)]
        fontconfig: Option<Value>,
        #[serde(default)]
        vendors: Value,
    }
    let mut envelope: Envelope = serde_json::from_slice(payload).map_err(|e| e.to_string())?;
    let ca = envelope.pins.get_mut("ca-certificates").ok_or("Missing CA pin")?;
    if let Some(updated) = envelope.ca_certificates {
        *ca = updated;
    }
    if let Some(updated) = envelope.fontconfig {
        *envelope.pins.get_mut("fontconfig").ok_or("Missing fontconfig pin")? = updated;
    }
    let mut snapshot = Snapshot::checked(envelope.pins)?;
    snapshot.vendors = envelope.vendors;
    #[cfg(feature = "integrated")]
    {
        let package = snapshot.find("ca-certificates")?.ok_or("Missing CA pin")?;
        crate::preparation::script_exemptions::approved_digest(&package)
            .map_err(|e| e.to_string())?;
    }
    Ok(snapshot)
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
    vendors: Value,
}

impl Snapshot {
    #[cfg(feature = "integrated")]
    pub(super) fn vendor(&self, name: &str) -> Result<Package, String> {
        let pin: vendors::Release = serde_json::from_value(self.vendors[name].clone())
            .map_err(|_| format!("Missing or invalid signed {name} release"))?;
        pin.package(name)
    }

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
        Ok(Self { entries, vendors: Value::Null })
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
        let mut snapshot = Snapshot::parse(
            &std::fs::read_to_string("preparation/core-post-install/pins.json").unwrap(),
        )
        .unwrap();
        snapshot.vendors = serde_json::from_slice(&std::fs::read("preparation/core-post-install/vendors.json").unwrap()).unwrap();
        snapshot
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{
        Mock, MockServer, ResponseTemplate,
        matchers::{method, path},
    };

    #[test]
    fn fontconfig_replacement_requires_a_matching_pin() {
        let current = &fixture().entries["fontconfig"];
        let old: Value = serde_json::from_str(include_str!(
            "../../preparation/core-post-install/legacy-fontconfig.json"
        )).unwrap();
        assert_ne!(old["post_install_steps"], current["post_install_steps"]);
        let mut envelope = serde_json::json!({
            "pins": {"ca-certificates": fixture().entries["ca-certificates"], "fontconfig": old},
            "fontconfig": current
        });
        let parse = |body: &Value| signed_snapshot(&serde_json::to_vec(body).unwrap());
        assert_eq!(parse(&envelope).unwrap().entries["fontconfig"], *current);
        let mut previous = envelope.clone();
        previous.as_object_mut().unwrap().remove("fontconfig");
        assert_eq!(parse(&previous).unwrap().entries["fontconfig"], old);
        envelope["fontconfig"]["name"] = "other".into();
        assert!(parse(&envelope).is_err());
        envelope["fontconfig"] = current.clone();
        envelope["pins"].as_object_mut().unwrap().remove("fontconfig");
        assert!(parse(&envelope).is_err());
    }

    #[cfg(feature = "integrated")]
    #[test]
    fn only_authenticated_ca_overrides_can_authorize_changed_scripts() {
        // Exercise the payload after CMS authentication. The production parser
        // only reaches this point after verification by the Swift bridge.
        use crate::preparation::script_exemptions::approved_digest;
        let old = &fixture().entries["ca-certificates"];
        let mut candidate = old.clone();
        let script = b"printf '%s\\n' \"$1\" \"$2\" > observed\n";
        candidate["irnbru_reviewed_scripts"]["libexec/post-install"] =
            crate::preparation::hash(script).into();
        candidate["versions"]["stable"] = "2099-01-01".into();
        let mut envelope = serde_json::json!({
            "pins": {"ca-certificates": old}, "caCertificates": candidate
        });
        let parse = |body: &Value| signed_snapshot(&serde_json::to_vec(body).unwrap());
        let pins = parse(&envelope).unwrap();
        let package = pins.find("ca-certificates").unwrap().unwrap();
        assert_eq!(package.metadata, candidate);
        // Legacy clients select only the original pins object.
        let legacy = Snapshot::parse(&envelope["pins"].to_string()).unwrap();
        assert_eq!(legacy.entries["ca-certificates"], *old);
        let live = parse_metadata(candidate.clone()).unwrap();
        assert!(approved_digest(&live).is_err());
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().canonicalize().unwrap();
        std::fs::create_dir(root.join("libexec")).unwrap();
        let path = root.join("libexec/post-install");
        std::fs::write(&path, script).unwrap();
        let run = |p: &Package| crate::preparation::script_exemptions::run_fixture(p, &root);
        assert!(run(&legacy.find("ca-certificates").unwrap().unwrap()).is_err());
        assert!(!root.join("observed").exists());
        run(&package).unwrap();
        assert_eq!(std::fs::read_to_string(root.join("observed")).unwrap(),
            format!("{0}/share/ca-certificates/cacert.pem\n{0}/etc/ca-certificates/cert.pem\n", root.display()));
        std::fs::write(&path, b"touch unexpected").unwrap();
        assert!(run(&package).is_err());
        std::fs::remove_file(&path).unwrap();
        std::fs::write(root.join("other"), script).unwrap();
        std::os::unix::fs::symlink("../other", path).unwrap();
        assert!(run(&package).is_err());
        for bad in [Value::Null, serde_json::json!({"libexec/post-install":"invalid"})] {
            envelope["caCertificates"]["irnbru_reviewed_scripts"] = bad;
            assert!(parse(&envelope).is_err());
        }
        envelope["caCertificates"] = candidate;
        envelope["caCertificates"]["post_install_steps"][0]["args"][0] = "other".into();
        assert!(parse(&envelope).is_err());
        assert!(parse(&serde_json::json!({"pins":{}})).is_err());
    }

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
