//! Resolve a tap to one immutable raw-content snapshot. GitHub uses numeric
//! repository URLs for moved repositories; ordinary catalog requests never follow redirects.
use super::Catalog;
use reqwest::{StatusCode, header::LOCATION};
use serde::Deserialize;

const API: &str = "https://api.github.com";

fn moved_head(location: &str) -> Result<&str, String> {
    let id = location
        .strip_prefix("https://api.github.com/repositories/")
        .and_then(|path| path.strip_suffix("/commits/HEAD"))
        .ok_or("unexpected GitHub tap HEAD redirect")?;
    if !id.bytes().all(|b| b.is_ascii_digit()) || !id.parse::<u64>().is_ok_and(|n| n > 0) {
        return Err("invalid GitHub repository ID in HEAD redirect".into());
    }
    Ok(location)
}

#[derive(Deserialize)]
struct Commit {
    sha: String,
    url: String,
}

impl Commit {
    fn snapshot(self) -> Result<(String, String), String> {
        if self.sha.len() != 40 || !self.sha.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("invalid tap revision".into());
        }
        let repo = self
            .url
            .strip_prefix("https://api.github.com/repos/")
            .and_then(|path| path.strip_suffix(&format!("/commits/{}", self.sha)))
            .ok_or("unexpected canonical tap commit URL")?;
        let (owner, name) = repo
            .split_once('/')
            .ok_or("missing canonical tap repository")?;
        if ![owner, name].iter().all(|s| {
            !s.is_empty()
                && *s != "."
                && *s != ".."
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
        }) {
            return Err("invalid canonical tap repository".into());
        }
        Ok((repo.to_owned(), self.sha))
    }
}

impl Catalog {
    pub(crate) async fn tap_head(&self, repo: &str) -> Result<(String, String), String> {
        let url = format!("{API}/repos/{repo}/commits/HEAD");
        crate::cancel::until(async {
            let get = |url: &str| self.client.get(url).send();
            let mut response = get(&url).await.map_err(|e| e.to_string())?;
            if response.status() == StatusCode::MOVED_PERMANENTLY {
                let location = response
                    .headers()
                    .get(LOCATION)
                    .and_then(|v| v.to_str().ok())
                    .ok_or("missing GitHub tap HEAD redirect location")?;
                response = get(moved_head(location)?)
                    .await
                    .map_err(|e| e.to_string())?;
            }
            let body = Self::bounded_text(response, &url, 2 << 20)
                .await?
                .ok_or("tap HEAD not found")?;
            serde_json::from_str::<Commit>(&body)
                .map_err(|e| e.to_string())?
                .snapshot()
        })
        .await
        .map_err(|e| e.to_string())?
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn follows_only_the_numeric_github_head_endpoint() {
        let valid = format!("{API}/repositories/42411229/commits/HEAD");
        assert_eq!(moved_head(&valid).unwrap(), valid);
        for url in [
            valid.replace("https:", "http:"),
            valid.replace("api.github.com", "example.org"),
            valid.replace("42411229", "../1"),
            valid.replace("42411229", "0"),
            valid.replace("HEAD", "main"),
            format!("{valid}?ref=main"),
        ] {
            assert!(moved_head(&url).is_err());
        }
    }

    #[test]
    fn canonical_repository_and_commit_are_bound_together() {
        let sha = "a".repeat(40);
        let commit = |url| Commit {
            sha: sha.clone(),
            url,
        };
        let url = format!("{API}/repos/moved/homebrew-tap/commits/{sha}");
        assert_eq!(
            commit(url.clone()).snapshot().unwrap(),
            ("moved/homebrew-tap".into(), sha.clone())
        );
        for invalid in [
            url.replace(&sha, &"b".repeat(40)),
            url.replace("moved", ".."),
            url.replace("moved", "owner/another"),
            url.replace("api.github.com", "other.example"),
        ] {
            assert!(commit(invalid).snapshot().is_err());
        }
    }
}
