//! Resolve each public GitHub tap to one immutable commit using smart HTTPS.
use super::Catalog;
use crate::tap::git::{advertised_head, discovery_url};
use reqwest::{StatusCode, Url, header::LOCATION};
use std::{
    collections::BTreeMap,
    sync::{Arc, LazyLock, Mutex},
    time::{Duration, Instant},
};
use tokio::sync::Mutex as AsyncMutex;

type TapHead = (String, String);

struct CachedHead {
    result: Result<TapHead, String>,
    expires: Instant,
}

type HeadEntry = Arc<AsyncMutex<Option<CachedHead>>>;

// CLI redirect resolution creates a catalog per argument. Share lookups across
// catalogs in the same process, including requests for the same tap in flight.
static HEADS: LazyLock<Mutex<BTreeMap<String, HeadEntry>>> = LazyLock::new(Mutex::default);

fn valid_repo(repo: &str) -> bool {
    repo.split_once('/').is_some_and(|(owner, name)| {
        [owner, name].iter().all(|part| {
            !matches!(*part, "" | "." | "..")
                && part
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"._-".contains(&byte))
        })
    })
}

fn repository_redirect(url: &Url, location: &str) -> Result<Url, String> {
    let next = url.join(location).map_err(|e| e.to_string())?;
    if next.origin() != url.origin()
        || !next.username().is_empty()
        || next.password().is_some()
        || next.query().is_some()
        || next.fragment().is_some()
        || !valid_repo(&next.path()[1..])
    {
        return Err("unexpected GitHub tap repository redirect".into());
    }
    Ok(next)
}

impl Catalog {
    pub(crate) async fn tap_head(&self, repo: &str) -> Result<TapHead, String> {
        self.tap_head_at("https://github.com", repo).await
    }

    async fn tap_head_at(&self, origin: &str, repo: &str) -> Result<TapHead, String> {
        if !valid_repo(repo) {
            return Err("invalid GitHub tap repository".into());
        }
        let key = format!("{origin}/{repo}");
        let url = Url::parse(&key).map_err(|e| e.to_string())?;
        let entry = {
            let mut heads = HEADS.lock().unwrap();
            let now = Instant::now();
            heads.retain(|_, entry| {
                Arc::strong_count(entry) > 1
                    || entry.try_lock().is_ok_and(|cached| {
                        cached.as_ref().is_some_and(|head| head.expires > now)
                    })
            });
            heads.entry(key).or_default().clone()
        };

        crate::cancel::until(async {
            let mut cached = entry.lock().await;
            if let Some(head) = cached.as_ref().filter(|head| head.expires > Instant::now()) {
                return head.result.clone();
            }

            let result = self.fetch_tap_head(url).await;
            let lifetime = if result.is_ok() { 60 } else { 5 };
            *cached = Some(CachedHead {
                result: result.clone(),
                expires: Instant::now() + Duration::from_secs(lifetime),
            });
            result
        })
        .await
        .map_err(|e| e.to_string())?
    }

    async fn fetch_tap_head(&self, mut url: Url) -> Result<TapHead, String> {
        // GitHub may serve upload-pack at an old repository name with no HTTP
        // redirect. Its repository page supplies the canonical name in Location.
        for _ in 0..5 {
            let response = self
                .client
                .head(url.clone())
                .send()
                .await
                .map_err(|e| e.to_string())?;
            match response.status() {
                StatusCode::MOVED_PERMANENTLY
                | StatusCode::FOUND
                | StatusCode::TEMPORARY_REDIRECT
                | StatusCode::PERMANENT_REDIRECT => {
                    let location = response
                        .headers()
                        .get(LOCATION)
                        .and_then(|value| value.to_str().ok())
                        .ok_or("missing GitHub tap repository redirect location")?;
                    url = repository_redirect(&url, location)?;
                }
                status if status.is_success() => {
                    let discovery = discovery_url(&format!("{url}.git")).map_err(|e| e.to_string())?;
                    let response = self
                        .client
                        .get(discovery.clone())
                        .send()
                        .await
                        .map_err(|e| e.to_string())?;
                    if !response.status().is_success() {
                        return Err(format!("HTTP {} fetching {discovery}", response.status()));
                    }
                    let head = advertised_head(response).await.map_err(|e| e.to_string())?;
                    return Ok((url.path()[1..].to_owned(), head));
                }
                status => return Err(format!("HTTP {status} fetching {url}")),
            }
        }
        Err("GitHub tap repository exceeded four redirects".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{
        Mock, MockServer, ResponseTemplate,
        matchers::{method, path, query_param},
    };

    const SHA: &str = "5ddf5fe8fa0803bb0d4946fe882b464180df851a";

    fn advertisement(first: &str) -> String {
        format!(
            "001e# service=git-upload-pack\n0000{:04x}{first}0000",
            first.len() + 4
        )
    }

    #[tokio::test]
    async fn renamed_tap_uses_git_head_and_coalesces_lookups() {
        let server = MockServer::start().await;
        Mock::given(method("HEAD"))
            .and(path("/old/homebrew-tools"))
            .respond_with(
                ResponseTemplate::new(301)
                    .insert_header("Location", format!("{}/new/homebrew-tools", server.uri())),
            )
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("HEAD"))
            .and(path("/new/homebrew-tools"))
            .respond_with(ResponseTemplate::new(200))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/new/homebrew-tools.git/info/refs"))
            .and(query_param("service", "git-upload-pack"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_delay(Duration::from_millis(20))
                    .set_body_string(advertisement(&format!(
                        "{SHA} HEAD\0symref=HEAD:refs/heads/main\n"
                    ))),
            )
            .expect(1)
            .mount(&server)
            .await;

        let origin = server.uri();
        let first = Catalog::for_update_test(origin.clone());
        let second = Catalog::for_update_test(origin.clone());
        let (one, two) = tokio::join!(
            first.tap_head_at(&origin, "old/homebrew-tools"),
            second.tap_head_at(&origin, "old/homebrew-tools")
        );
        let expected = ("new/homebrew-tools".to_owned(), SHA.to_owned());
        assert_eq!(one.unwrap(), expected);
        assert_eq!(two.unwrap(), expected);
        assert_eq!(
            first.tap_head_at(&origin, "old/homebrew-tools").await.unwrap(),
            expected
        );
    }

    #[test]
    fn redirects_stay_on_the_same_origin_and_repository_route() {
        let url = Url::parse("https://github.com/old/homebrew-tools").unwrap();
        assert!(repository_redirect(&url, "/new/homebrew-tools").is_ok());
        for location in [
            "http://github.com/new/homebrew-tools",
            "https://github.com:444/new/homebrew-tools",
            "https://user@github.com/new/homebrew-tools",
            "https://example.org/new/homebrew-tools",
            "/new/homebrew-tools?ref=main",
            "/new/homebrew-tools#readme",
            "/new/homebrew-tools/info/refs",
            "/new/%2Fhomebrew-tools",
        ] {
            assert!(repository_redirect(&url, location).is_err(), "{location}");
        }
    }

    #[tokio::test]
    async fn git_advertisement_must_pin_head_to_a_commit() {
        let server = MockServer::start().await;
        let malformed = [
            advertisement(&format!("{SHA} refs/heads/main\n")),
            advertisement(&format!("{} HEAD\0symref=HEAD:refs/heads/main\n", "0".repeat(40))),
            advertisement(&format!("{} HEAD\n", "z".repeat(40))),
            "001e# service=git-upload-pack\n0000ffffshort".into(),
            "not a Git advertisement".into(),
        ];
        for (index, body) in malformed.into_iter().enumerate() {
            let route = format!("/bad-{index}");
            Mock::given(path(&route))
                .respond_with(ResponseTemplate::new(200).set_body_string(body))
                .mount(&server)
                .await;
            let response = reqwest::get(format!("{}{route}", server.uri())).await.unwrap();
            assert!(advertised_head(response).await.is_err());
        }
    }
}
