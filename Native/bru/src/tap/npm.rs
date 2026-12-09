// The npm process has no sockets. Serve only bounded registry GETs and record
// the exact bytes used by the resolver and approved for publication.
use super::homebrew::{DownloadReview, artifact_request};
use crate::{Result, preparation::hash};
use base64::{Engine, engine::general_purpose::STANDARD};
use chrono::{DateTime, TimeDelta, Utc};
use sha2::{Digest, Sha512};
use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::{Read, Seek},
    os::unix::fs::OpenOptionsExt,
    path::Path,
};

fn old_enough(published: &serde_json::Value, now: DateTime<Utc>) -> bool {
    published
        .as_str()
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .is_some_and(|time| time <= now - TimeDelta::hours(24))
}

// npm sees the formula source as a local tarball, so npm's registry resolver
// cannot apply its minimum age to that release. Bind its bytes to the dated
// registry version before handing the archive to the formula.
pub(super) async fn check_source(
    review: &DownloadReview,
    file: &mut fs::File, gate: Option<&super::review::Gate>,
) -> Result<Option<DownloadReview>> {
    for address in &review.urls {
        let mut url = reqwest::Url::parse(address)?;
        if url.host_str() != Some("registry.npmjs.org") {
            continue;
        }
        url.set_query(None);
        let (package, _) = url
            .path()
            .rsplit_once("/-/")
            .ok_or("cannot identify npm source release")?;
        let mut metadata_url = url.clone();
        metadata_url.set_path(package);
        if let Some(gate) = gate { gate.approve(vec![super::review::Input::new(&metadata_url, "registry metadata")])?; }
        let body = fetch(&metadata_url, 32 << 20).await?;
        let metadata: serde_json::Value = serde_json::from_slice(&body)?;
        let versions = metadata["versions"]
            .as_object()
            .ok_or("missing npm source versions")?;
        let (version, release) = versions
            .iter()
            .find(|(_, release)| release["dist"]["tarball"].as_str() == Some(url.as_str()))
            .ok_or("unrecognized npm source tarball")?;
        if !old_enough(&metadata["time"][version], Utc::now()) {
            return Err(format!("npm source {package}@{version} requires a verified publication time at least 24 hours ago").into());
        }
        let mut digest = Sha512::new();
        file.rewind()?;
        let mut buffer = [0; 65536];
        loop {
            let count = file.read(&mut buffer)?;
            if count == 0 {
                break;
            }
            digest.update(&buffer[..count]);
        }
        file.rewind()?;
        let integrity = format!("sha512-{}", STANDARD.encode(digest.finalize()));
        if release["dist"]["integrity"].as_str() != Some(&integrity) {
            return Err("npm source tarball integrity mismatch".into());
        }
        return Ok(Some(DownloadReview {
            urls: vec![metadata_url.into()],
            sha256: hash(&body),
        }));
    }
    Ok(None)
}

// The immutable archive snapshot is separate from the writable npm build tree.
pub(super) fn review_lock(root: &Path, gate: &super::review::Gate) -> Result<()> {
    for filename in ["npm-shrinkwrap.json", "package-lock.json"] {
        let lock = root.join(filename);
        if !lock.is_file() { continue; }
        if lock.metadata()?.len() > 64 << 20 { return Err("oversized npm lockfile".into()); }
        let data: serde_json::Value = serde_json::from_reader(fs::File::open(lock)?)?;
        let mut inputs = Vec::new();
        if let Some(packages) = data["packages"].as_object() {
            for item in packages.values() {
                let (Some(raw), Some(integrity)) = (item["resolved"].as_str(), item["integrity"].as_str()) else { continue };
                let url = reqwest::Url::parse(raw)?;
                if url.origin().ascii_serialization() != "https://registry.npmjs.org" ||
                    !integrity.strip_prefix("sha512-").is_some_and(|s| STANDARD.decode(s).is_ok_and(|b| b.len() == 64)) { continue; }
                let Some((name, _)) = url.path().rsplit_once("/-/") else { continue };
                let mut metadata = url.clone();
                metadata.set_path(name);
                inputs.push(super::review::Input::new(&metadata, "registry metadata"));
                inputs.push(super::review::Input::new(&url, integrity));
            }
        }
        gate.approve(inputs)?;
        break;
    }
    Ok(())
}

pub(super) struct Registry {
    bytes: usize,
    expanded: u64,
    index: usize,
    members: usize,
    integrities: BTreeMap<String, String>,
}

impl Registry {
    pub fn new() -> Self {
        Self {
            bytes: 0,
            expanded: 0,
            index: 0,
            members: 0,
            integrities: BTreeMap::new(),
        }
    }

    pub fn poll(&mut self, job: &Path, reviews: &mut Vec<DownloadReview>, gate: Option<&super::review::Gate>) -> Result<()> {
        let path = job.join("npm-work").join(format!("request-{}", self.index));
        let mut signal = match OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)
        {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            result => result?,
        };
        if !signal.metadata()?.is_file() || signal.metadata()?.len() > 1024 || reviews.len() >= 8192
        {
            return Err("npm registry request exceeds limit".into());
        }
        let mut raw = String::new();
        signal.read_to_string(&mut raw)?;
        let url = reqwest::Url::parse(&raw)?;
        if url.origin().ascii_serialization() != "https://registry.npmjs.org"
            || url.query().is_some()
            || url.fragment().is_some()
            || !url.username().is_empty()
            || url.password().is_some()
            || !url
                .path()
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"/@%-._~".contains(&b))
        {
            return Err("npm dependency requires a non-registry download".into());
        }
        // The Ruby handshake is synchronous even when called from a Tokio transaction.
        let pin = if url.path().ends_with(".tgz") {
            format!("sha512-{}", self.integrities.get(url.as_str()).ok_or("unverified npm tarball")?)
        } else { "registry metadata".into() };
        if let Some(gate) = gate { gate.approve(vec![super::review::Input::new(&url, &pin)])?; }
        let remaining = (16usize << 30) - self.bytes;
        let body = std::thread::scope(|scope| {
            scope
                .spawn(|| {
                    let runtime = tokio::runtime::Builder::new_current_thread()
                        .enable_all()
                        .build()
                        .map_err(|e| e.to_string())?;
                    runtime
                        .block_on(fetch(&url, remaining.min(if url.path().ends_with(".tgz") { 512 << 20 } else { 64 << 20 })))
                        .map_err(|e| e.to_string())
                })
                .join()
                .map_err(|_| "npm fetch worker terminated")?
        })?;
        if url.path().ends_with(".tgz") {
            let expected = self
                .integrities
                .get(url.as_str())
                .ok_or("npm tarball requires registry SHA-512 integrity and a verified publication time at least 24 hours ago")?;
            if STANDARD.encode(Sha512::digest(&body)) != *expected {
                return Err("npm registry tarball integrity mismatch".into());
            }
            // Validate the same decompression stream we meter, including trailing padding.
            let allowance = (8u64 << 30).min((64u64 << 30) - self.expanded);
            let decoder = flate2::read::MultiGzDecoder::new(body.as_slice()).take(allowance + 1);
            let mut tar = tar::Archive::new(decoder);
            for (index, entry) in tar.entries()?.raw(true).enumerate() {
                let entry = entry?;
                self.members += 1;
                if self.members > 1_000_000
                    || index >= 1_000_000
                    || !entry.header().entry_type().is_file()
                        && !entry.header().entry_type().is_dir()
                    || !crate::preparation::safe_path(
                        entry
                            .path()?
                            .to_str()
                            .ok_or("invalid npm archive name")?
                            .trim_end_matches('/'),
                    )
                {
                    return Err("unsupported npm dependency archive member".into());
                }
            }
            let mut decoder = tar.into_inner();
            std::io::copy(&mut decoder, &mut std::io::sink())?;
            if decoder.limit() == 0 { return Err("expanded npm dependency budget exceeded".into()); }
            self.expanded += allowance + 1 - decoder.limit();
        } else {
            let metadata: serde_json::Value = serde_json::from_slice(&body)?;
            let versions = metadata["versions"]
                .as_object()
                .ok_or("expected npm package metadata")?;
            let now = Utc::now();
            for (number, version) in versions {
                if !old_enough(&metadata["time"][number], now) {
                    continue;
                }
                let dist = &version["dist"];
                if let (Some(url), Some(sha)) = (
                    dist["tarball"].as_str(),
                    dist["integrity"]
                        .as_str()
                        .and_then(|s| s.strip_prefix("sha512-")),
                ) {
                    if url.len() <= 1024 && sha.len() == 88 {
                        self.integrities.insert(url.to_owned(), sha.to_owned());
                    }
                }
            }
        }
        self.bytes += body.len();
        reviews.push(DownloadReview {
            urls: vec![url.into()],
            sha256: hash(&body),
        });
        let replies = job.join("npm-replies");
        let temp = replies.join("pending");
        fs::write(&temp, body)?;
        fs::rename(temp, replies.join(self.index.to_string()))?;
        self.index += 1;
        Ok(())
    }
}

async fn fetch(url: &reqwest::Url, limit: usize) -> Result<Vec<u8>> {
    let mut response = artifact_request(url).await?.error_for_status()?;
    if !response.status().is_success() {
        return Err("unexpected npm registry redirect".into());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if bytes.len() + chunk.len() > limit {
            return Err("npm registry download budget exceeded".into());
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

// Pre-spawned before the network worker enters Seatbelt. Only its private pipe
// supplies the selected core kegs. Ruby cannot choose a tool or a library path.
pub fn child(args: &[String]) -> Result<()> {
    use super::build_dependencies::Closure;
    use std::{ffi::CString, os::unix::process::CommandExt, process::Command};
    let [job, output] = args else {
        return Err("invalid npm workspace".into());
    };
    let job = Path::new(job);
    let output = Path::new(output);
    if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() }
        || job.canonicalize()? != job
        || job.parent() != output.parent()
    {
        return Err("invalid npm build identity or workspace".into());
    }
    let mut input = Vec::new();
    std::io::stdin().take(65537).read_to_end(&mut input)?;
    if input.len() > 65536 {
        return Err("build dependency graph exceeds limit".into());
    }
    let deps: Closure = serde_json::from_slice(&input)?;
    deps.validate(output)?;
    let tools = deps.0.get("node").ok_or("missing selected Node keg")?;
    let node = tools.join("bin/node");
    if node.canonicalize()? != node || !node.is_file() {
        return Err("expected selected Node executable".into());
    }
    let mut profile = include_str!("npm/build.sb").to_owned();
    for (key, value) in [
        ("NODE", node.clone()),
        ("TOOLS", tools.clone()),
        ("WORK", job.join("npm-work")),
        ("ARCHIVE", job.join("archive")),
        ("REPLIES", job.join("npm-replies")),
    ] {
        profile = profile.replace(
            &format!("(param \"{key}\")"),
            &serde_json::to_string(&value)?,
        );
    }
    let libraries = deps.library_dirs()?;
    for lib in &libraries {
        profile.push_str(&format!(
            "\n(allow file-read* file-map-executable (subpath {}))",
            serde_json::to_string(lib)?
        ));
    }
    let search = std::env::join_paths(libraries)?;
    crate::preparation_sandbox::apply(&CString::new(profile)?)?;
    Err(Command::new(node)
        .env("DYLD_LIBRARY_PATH", search)
        .args([
            "--jitless",
            "--no-addons",
            "-e",
            include_str!("npm/install.cjs"),
            "--",
        ])
        .arg(job)
        .exec()
        .into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn npm_age_uses_a_full_day_and_requires_a_valid_timestamp() {
        let now = "2026-12-07T13:00:00Z".parse().unwrap();
        assert!(old_enough(&json!("2026-12-06T13:00:00Z"), now));
        assert!(!old_enough(&json!("2026-12-06T13:00:00.001Z"), now));
        assert!(!old_enough(&json!("2026-12-08T00:00:00Z"), now));
        assert!(!old_enough(&json!(null), now));
        assert!(!old_enough(&json!("unknown"), now));
    }
}
