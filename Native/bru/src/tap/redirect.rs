//! Resolve Homebrew's tap-owned routing tables before asking the helper to
//! install a concrete package. The helper still reviews the canonical identity.
use super::homebrew::store_name;
use crate::{Result, catalog::Catalog};
use std::collections::{BTreeMap, BTreeSet};

pub async fn resolve(
    catalog: &Catalog,
    requested: &str,
    pins: Option<&BTreeMap<String, String>>,
) -> Result<(String, Option<String>)> {
    resolve_at(
        catalog,
        requested,
        pins,
        "https://raw.githubusercontent.com",
    )
    .await
}

async fn resolve_at(
    catalog: &Catalog,
    requested: &str,
    pins: Option<&BTreeMap<String, String>>,
    raw: &str,
) -> Result<(String, Option<String>)> {
    let mut name = requested.to_owned();
    let mut visited = BTreeSet::new();
    let mut snapshots = BTreeMap::new();
    loop {
        store_name(&name).ok_or("invalid qualified tap formula")?;
        if !visited.insert(name.clone()) || visited.len() > 16 {
            return Err("cycle or excessive redirects in tap metadata".into());
        }
        let (tap, leaf) = name.rsplit_once('/').unwrap();
        if tap == "homebrew/core" {
            return Ok((leaf.to_owned(), None));
        }
        if tap == "homebrew/cask" {
            return Err("tap migration targets a cask".into());
        }
        if !snapshots.contains_key(tap) {
            let (owner, short) = tap.split_once('/').unwrap();
            let repo = format!("{owner}/homebrew-{short}");
            let (repo, rev) = match pins {
                Some(pins) => {
                    let rev = pins
                        .get(tap)
                        .ok_or_else(|| format!("missing replay pin for {tap}"))?;
                    if rev.len() != 40 || !rev.bytes().all(|b| b.is_ascii_hexdigit()) {
                        return Err("invalid tap revision".into());
                    }
                    (repo, rev.clone())
                }
                None => catalog.tap_head(&repo).await?,
            };
            let snapshot = format!("{raw}/{repo}/{rev}");
            let fetch = async |file: &str| {
                let url = format!("{snapshot}/{file}.json");
                let body = catalog.text(&url, 1024 * 1024).await?;
                Ok::<_, Box<dyn std::error::Error>>(match body {
                    Some(json) => serde_json::from_str::<BTreeMap<String, String>>(&json)?,
                    None => BTreeMap::new(),
                })
            };
            let (migrations, renames) =
                tokio::try_join!(fetch("tap_migrations"), fetch("formula_renames"))?;
            snapshots.insert(tap.to_owned(), (rev, migrations, renames));
        }
        let (rev, migrations, renames) = &snapshots[tap];
        if let Some(target) = migrations.get(leaf).filter(|target| *target != leaf) {
            name = match target.split('/').count() {
                1 => format!("{tap}/{target}"),
                2 => format!("{target}/{leaf}"),
                3 => target.clone(),
                _ => return Err("invalid tap migration".into()),
            };
        } else if let Some(target) = renames.get(leaf) {
            name = format!("{tap}/{target}");
        } else {
            return Ok((name, Some(rev.clone())));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};

    #[tokio::test]
    async fn follows_pinned_chains_and_rejects_cycles_and_invalid_targets() {
        let server = MockServer::start().await;
        let rev = "a".repeat(40);
        let other_rev = "b".repeat(40);
        let pins = BTreeMap::from([
            ("a/tap".into(), rev.clone()),
            ("b/tap".into(), other_rev.clone()),
        ]);
        let catalog = Catalog::for_update_test(server.uri());
        for (file, body) in [
            (
                format!("/a/homebrew-tap/{rev}/formula_renames.json"),
                r#"{"old":"new","loop":"loop","bad":"../escape"}"#,
            ),
            (
                format!("/a/homebrew-tap/{rev}/tap_migrations.json"),
                r#"{"new":"b/tap/tool","core":"homebrew/core","original":"old","same":"same"}"#,
            ),
            (
                format!("/b/homebrew-tap/{other_rev}/formula_renames.json"),
                r#"{"tool":"final"}"#,
            ),
        ] {
            Mock::given(path(file))
                .respond_with(ResponseTemplate::new(200).set_body_string(body))
                .mount(&server)
                .await;
        }
        let raw = server.uri();
        let route = |name| resolve_at(&catalog, name, Some(&pins), &raw);
        assert_eq!(
            route("a/tap/original").await.unwrap(),
            ("b/tap/final".into(), Some(other_rev))
        );
        assert_eq!(route("a/tap/core").await.unwrap(), ("core".into(), None));
        assert_eq!(route("a/tap/same").await.unwrap().0, "a/tap/same");
        assert!(route("a/tap/loop").await.is_err());
        assert!(route("a/tap/bad").await.is_err());
    }
}
