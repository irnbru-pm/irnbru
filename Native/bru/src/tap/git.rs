//! Verify a GitHub snapshot against the commit and recursive Git tree before use.
use super::homebrew::{DownloadReview, artifact_client, artifact_response, extract_tar_stream};
use crate::Result;
use flate2::{Compression, read::GzDecoder, write::ZlibEncoder};
use reqwest::Url;
use sha1_checked::{Digest, Sha1};
use sha2::Digest as _;
use std::{
    fs::{self, File},
    io::{Read, Seek, Write},
    os::unix::fs::PermissionsExt,
    path::Path,
};

fn object(kind: &str, bytes: &[u8], database: Option<&Path>) -> Result<Vec<u8>> {
    let header = format!("{kind} {}\0", bytes.len());
    let mut hash = Sha1::default();
    hash.update(header.as_bytes());
    hash.update(bytes);
    let id = hash.try_finalize();
    if id.has_collision() {
        return Err("Git object hash collision".into());
    }
    if let Some(db) = database {
        let hex = super::hex(id.hash());
        let dir = db.join("objects").join(&hex[..2]);
        fs::create_dir_all(&dir)?;
        let path = dir.join(&hex[2..]);
        if !path.exists() {
            let mut encoder = ZlibEncoder::new(File::create_new(path)?, Compression::fast());
            encoder.write_all(header.as_bytes())?;
            encoder.write_all(bytes)?;
            encoder.finish()?;
        }
    }
    Ok(id.hash().to_vec())
}

fn tree(dir: &Path, database: Option<&Path>) -> Result<Vec<u8>> {
    let mut entries = Vec::new();
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| "invalid Git filename")?;
        if name.eq_ignore_ascii_case(".git") {
            return Err("unexpected Git metadata".into());
        }
        let ty = entry.file_type()?;
        let (mode, id, key) = if ty.is_dir() {
            ("40000", tree(&entry.path(), database)?, format!("{name}/"))
        } else if ty.is_file() {
            let mode = if entry.metadata()?.permissions().mode() & 0o111 == 0 {
                "100644"
            } else {
                "100755"
            };
            (
                mode,
                object("blob", &fs::read(entry.path())?, database)?,
                name.clone(),
            )
        } else {
            return Err("unsupported Git object type".into());
        };
        entries.push((key, format!("{mode} {name}\0"), id));
    }
    entries.sort_by(|a, b| a.0.cmp(&b.0));
    let mut data = Vec::new();
    for (_, entry, id) in entries {
        data.extend(entry.bytes());
        data.extend(id);
    }
    object("tree", &data, database)
}

fn packet(line: &str) -> String {
    format!("{:04x}{line}", line.len() + 4)
}

pub(super) async fn snapshot(
    remote: &str,
    revision: &str,
    work: &Path,
    database: Option<&Path>,
) -> Result<(File, DownloadReview)> {
    let url = Url::parse(remote)?;
    let repo = url.path().trim_start_matches('/').trim_end_matches(".git");
    if remote != format!("https://github.com/{repo}.git")
        && remote != format!("https://github.com/{repo}")
    {
        return Err("expected a GitHub HTTPS repository".into());
    }
    if repo.split('/').count() != 2
        || !repo.split('/').all(|p| {
            !p.is_empty()
                && p != "."
                && p != ".."
                && p.bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
        })
        || revision.len() != 40
        || !revision
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err("expected a repository and full Git commit pin".into());
    }
    let endpoint = Url::parse(&format!("https://github.com/{repo}.git/git-upload-pack"))?;
    let body = packet(&format!("want {revision} shallow filter\n"))
        + &packet("deepen 1\n")
        + &packet("filter tree:0\n")
        + "0000"
        + &packet("done\n");
    let mut response = artifact_client(&endpoint)
        .await?
        .post(endpoint.clone())
        .header("Content-Type", "application/x-git-upload-pack-request")
        .body(body)
        .send()
        .await?
        .error_for_status()?;
    let mut wire = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if wire.len() + chunk.len() > 1 << 20 {
            return Err("oversized Git commit response".into());
        }
        wire.extend(chunk);
    }
    let shallow = format!("0034shallow {revision}0000");
    let wire = wire.strip_prefix(shallow.as_bytes()).unwrap_or(&wire);
    let pack = wire
        .strip_prefix(b"0008NAK\nPACK\0\0\0\x02\0\0\0\x01")
        .ok_or("expected a single Git commit")?;
    let mut bytes = pack.iter();
    let mut byte = bytes.next().ok_or("missing Git object")?;
    if byte & 0x70 != 0x10 {
        return Err("expected packed Git commit".into());
    }
    while byte & 128 != 0 {
        byte = bytes.next().ok_or("invalid pack header")?;
    }
    let mut commit = Vec::new();
    flate2::read::ZlibDecoder::new(bytes.as_slice())
        .take(1048577)
        .read_to_end(&mut commit)?;
    if commit.len() > 1 << 20 || super::hex(&object("commit", &commit, database)?) != revision {
        return Err("Git commit verification failed".into());
    }
    let snapshot_url = Url::parse(&format!(
        "https://codeload.github.com/{repo}/tar.gz/{revision}"
    ))?;
    let (mut response, mut urls) = artifact_response(snapshot_url).await?;
    urls.insert(0, endpoint.to_string());
    urls.insert(0, remote.to_owned());
    let mut digest = sha2::Sha256::new();
    let mut file = tempfile::tempfile_in(work)?;
    while let Some(chunk) = response.chunk().await? {
        if file.stream_position()? + chunk.len() as u64 > 128 << 20 {
            return Err("oversized Git source archive".into());
        }
        digest.update(&chunk);
        file.write_all(&chunk)?;
    }
    file.rewind()?;
    let dir = tempfile::tempdir_in(work)?;
    extract_tar_stream(GzDecoder::new(&file), dir.path(), None, false)?;
    let root = dir.path().join(format!(
        "{}-{revision}",
        repo.split('/').next_back().unwrap()
    ));
    if fs::read_dir(dir.path())?.count() != 1 {
        return Err("unexpected Git archive layout".into());
    }
    let verified = super::hex(&tree(&root, database)?);
    if !commit.starts_with(format!("tree {verified}\n").as_bytes()) {
        return Err("Git tree verification failed".into());
    }
    file.rewind()?;

    Ok((
        file,
        DownloadReview {
            urls,
            sha256: super::hex(&digest.finalize()),
        },
    ))
}

pub(super) async fn swift_mirrors(
    file: &mut File,
    work: &Path,
    reviews: &mut Vec<DownloadReview>,
) -> Result<Vec<String>> {
    let dir = tempfile::tempdir_in(work)?;
    file.rewind()?;
    extract_tar_stream(GzDecoder::new(&*file), dir.path(), None, false)?;
    file.rewind()?;
    let root = fs::read_dir(dir.path())?
        .next()
        .ok_or("empty Git source")??
        .path();
    let lock = root.join("Package.resolved");
    if !root.join("Package.swift").is_file() || !lock.is_file() {
        return Ok(Vec::new());
    }
    if lock.metadata()?.len() > 256 << 10 {
        return Err("oversized Package.resolved".into());
    }
    let lock: serde_json::Value = serde_json::from_reader(File::open(lock)?)?;
    let pins = lock["pins"]
        .as_array()
        .or_else(|| lock["object"]["pins"].as_array())
        .ok_or("invalid Package.resolved")?;
    if pins.len() > 16 {
        return Err("too many SwiftPM dependencies".into());
    }
    let mut urls = Vec::new();
    for (index, pin) in pins.iter().enumerate() {
        let url = pin["location"]
            .as_str()
            .or_else(|| pin["repositoryURL"].as_str())
            .ok_or("missing SwiftPM repository")?;
        let rev = pin["state"]["revision"]
            .as_str()
            .ok_or("missing SwiftPM revision")?;
        let version = pin["state"]["version"]
            .as_str()
            .ok_or("expected versioned SwiftPM dependency")?;
        if version.len() > 100
            || !version.as_bytes().first().is_some_and(u8::is_ascii_digit)
            || !version
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b".-+".contains(&b))
            || version.contains("..")
            || version.ends_with('.')
            || version.ends_with(".lock")
        {
            return Err("invalid SwiftPM version".into());
        }
        let db = work.join("git-inputs").join(index.to_string());
        fs::create_dir(&db)?;
        let (_, review) = snapshot(url, rev, work, Some(&db)).await?;
        reviews.push(review);
        fs::create_dir_all(db.join("refs/tags"))?;
        fs::write(db.join("refs/tags").join(version), format!("{rev}\n"))?;
        fs::write(db.join("HEAD"), format!("{rev}\n"))?;
        fs::write(db.join("shallow"), format!("{rev}\n"))?;
        fs::write(db.join("config"), "[core]\n bare = true\n")?;
        urls.push(url.to_owned());
    }
    Ok(urls)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn git_tree_binds_filenames_contents_and_executable_bits() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("hello");
        fs::write(&path, b"world\n").unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        let initial = tree(tmp.path(), None).unwrap();
        assert_eq!(
            super::super::hex(&object("blob", b"world\n", None).unwrap()),
            "cc628ccd10742baea8241c5924df992b5c019f71"
        );
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).unwrap();
        assert_ne!(tree(tmp.path(), None).unwrap(), initial);
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        fs::write(&path, b"other\n").unwrap();
        assert_ne!(tree(tmp.path(), None).unwrap(), initial);
        fs::write(&path, b"world\n").unwrap();
        fs::rename(&path, tmp.path().join("other")).unwrap();
        assert_ne!(tree(tmp.path(), None).unwrap(), initial);
    }
}
