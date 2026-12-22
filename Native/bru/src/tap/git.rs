//! Fetch a pinned Git tree over reviewed smart HTTPS. No checkout, hooks, or Git network subprocess.
use super::homebrew::{DownloadReview, artifact_client, reviewed_response, extract_tar_stream};
use crate::Result;
use super::review::{Gate, Input};
use flate2::{Compression, read::GzDecoder, write::ZlibEncoder};
use reqwest::Url;
use sha1_checked::{Digest, Sha1};
use sha2::Digest as _;
use std::{
    fs::{self, File},
    io::{Read, Seek, Write},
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

fn packet(line: &str) -> String {
    format!("{:04x}{line}", line.len() + 4)
}

const UPLOAD_PACK_ADVERTISEMENT: &[u8] = b"001e# service=git-upload-pack\n0000";

async fn read_advertisement(mut response: reqwest::Response) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if chunk.len() > (16 << 20) - bytes.len() {
            return Err("oversized Git advertisement".into());
        }
        bytes.extend_from_slice(&chunk);
    }
    if !bytes.starts_with(UPLOAD_PACK_ADVERTISEMENT) {
        return Err("invalid Git advertisement".into());
    }
    Ok(bytes)
}

pub(crate) async fn advertised_head(response: reqwest::Response) -> Result<String> {
    let bytes = read_advertisement(response).await?;
    let refs = &bytes[UPLOAD_PACK_ADVERTISEMENT.len()..];
    let packet_len = refs
        .get(..4)
        .and_then(|len| std::str::from_utf8(len).ok())
        .and_then(|len| usize::from_str_radix(len, 16).ok())
        .ok_or("invalid Git ref packet length")?;
    let first = refs.get(4..packet_len).ok_or("truncated Git ref packet")?;
    let (oid, name) = first.split_at_checked(40).ok_or("missing Git HEAD")?;
    if !(name.starts_with(b" HEAD\0") || name == b" HEAD\n" || name == b" HEAD")
        || !oid.iter().all(u8::is_ascii_hexdigit)
        || oid.iter().all(|&byte| byte == b'0')
    {
        return Err("missing or invalid Git HEAD".into());
    }
    Ok(std::str::from_utf8(oid)?.to_ascii_lowercase())
}

pub(crate) fn discovery_url(remote: &str) -> Result<Url> {
    let mut url = Url::parse(remote)?;
    if url.query().is_some() || url.fragment().is_some() { return Err("invalid Git remote".into()); }
    let path = format!("{}/info/refs", url.path().trim_end_matches('/'));
    url.set_path(&path);
    url.set_query(Some("service=git-upload-pack"));
    Ok(url)
}

pub(super) async fn snapshot(
    remote: &str, revision: &str, work: &Path, database: Option<&Path>, gate: Option<&Gate>,
) -> Result<(File, DownloadReview)> {
    let oid = git2::Oid::from_str(revision)?;
    if oid.to_string() != revision { return Err("expected full Git commit pin".into()); }
    let discovery = discovery_url(remote)?;
    let (advert, mut urls) = reviewed_response(discovery, revision, gate).await?;
    let mut endpoint = advert.url().clone();
    let base = endpoint.path().strip_suffix("/info/refs").ok_or("unexpected Git discovery redirect")?;
    endpoint.set_path(&format!("{base}/git-upload-pack"));
    endpoint.set_query(None);
    let capabilities = read_advertisement(advert).await?;
    let shallow = capabilities.split(|b| b.is_ascii_whitespace() || *b == 0).any(|s| s == b"shallow");
    let mut body = packet(&format!("want {revision}\n"));
    if shallow { body += &packet("deepen 1\n"); }
    body += "0000";
    body += &packet("done\n");
    let mut response = artifact_client(&endpoint).await?.post(endpoint.clone())
        .header("Content-Type", "application/x-git-upload-pack-request").body(body).send().await?;
    if !response.status().is_success() { return Err(format!("Git upload-pack returned {}", response.status()).into()); }
    urls.insert(0, remote.to_owned());
    urls.push(endpoint.into());
    let temp = tempfile::tempdir_in(work)?;
    let repo = git2::Repository::init_opts(temp.path(), git2::RepositoryInitOptions::new().bare(true).external_template(false))?;
    let odb = repo.odb()?;
    let mut writer = odb.packwriter()?;
    let mut header = Vec::new();
    let mut started = false;
    let mut size = 0u64;
    while let Some(chunk) = response.chunk().await? {
        size += chunk.len() as u64;
        if size > 2 << 30 { return Err("oversized Git pack".into()); }
        if started { writer.write_all(&chunk)?; continue; }
        header.extend(chunk);
        let shallow_line = format!("shallow {revision}");
        let with_lf = packet(&(shallow_line.clone() + "\n")) + "0000";
        let without_lf = packet(&shallow_line) + "0000";
        let line = header.strip_prefix(with_lf.as_bytes()).or_else(|| header.strip_prefix(without_lf.as_bytes())).unwrap_or(&header);
        if let Some(pack) = line.strip_prefix(b"0008NAK\n") {
            writer.write_all(pack)?;
            started = true;
            header.clear();
        } else if header.len() > 1024 { return Err("unexpected Git pack framing".into()); }
    }
    if !started { return Err("missing Git pack".into()); }
    writer.commit()?;
    let commit = odb.read(oid)?;
    if commit.kind() != git2::ObjectType::Commit || object("commit", commit.data(), database)? != oid.as_bytes() {
        return Err("Git commit verification failed".into());
    }
    let tree = repo.find_commit(oid)?.tree_id();
    let mut tar = tar::Builder::new(flate2::write::GzEncoder::new(tempfile::tempfile_in(work)?, Compression::fast()));
    let mut pending = vec![(tree, String::from("source"), 0)];
    let mut entries = 0usize;
    let mut expanded = 0u64;
    while let Some((oid, parent, depth)) = pending.pop() {
        let raw = odb.read(oid)?;
        if depth >= super::homebrew::MAX_PATH_DEPTH || raw.kind() != git2::ObjectType::Tree || object("tree", raw.data(), database)? != oid.as_bytes() {
            return Err("invalid Git tree".into());
        }
        for entry in repo.find_tree(oid)?.iter() {
            entries += 1;
            let name = entry.name().ok_or("non-UTF8 Git path")?;
            let path = format!("{parent}/{name}");
            if entries > super::homebrew::MAX_ARCHIVE_MEMBERS || name.contains('/') || name.eq_ignore_ascii_case(".git") || !crate::preparation::safe_path(&path) {
                return Err("invalid Git source member".into());
            }
            match entry.filemode_raw() {
                0o040000 => pending.push((entry.id(), path, depth + 1)),
                mode @ (0o100644 | 0o100755 | 0o120000) => {
                    let (size, kind) = odb.read_header(entry.id())?;
                    expanded += size as u64;
                    if kind != git2::ObjectType::Blob || expanded > 16 << 30 || size as u64 > zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
                        return Err("invalid Git source blob".into());
                    }
                    let blob = odb.read(entry.id())?;
                    if object("blob", blob.data(), database)? != entry.id().as_bytes() { return Err("Git blob verification failed".into()); }
                    let mut h = tar::Header::new_gnu();
                    if mode == 0o120000 {
                        let target = std::str::from_utf8(blob.data())?;
                        if target.is_empty() || target.len() > 1024 || target.bytes().any(|b| b < 32 || b == 127) {
                            return Err("invalid Git symlink".into());
                        }
                        // PathKit's pinned test fixture links to /usr/bin/swift. In an
                        // offline SwiftPM mirror only, validate it as the inert text
                        // that Git checks out with core.symlinks=false. Never extract
                        // an absolute link into a source tree.
                        if database.is_some() && revision == "3bfd2737b700b9a36565a8c94f4ad2b050a5e574"
                            && path == "source/Tests/PathKitTests/Fixtures/symlinks/swift"
                            && target == "/usr/bin/swift" {
                            fs::write(work.join("git-inputs/text-symlinks"), b"")?;
                            h.set_size(size as u64);
                            h.set_mode(0o644);
                            tar.append_data(&mut h, path, blob.data())?;
                            continue;
                        }
                        h.set_size(0);
                        h.set_entry_type(tar::EntryType::Symlink);
                        tar.append_link(&mut h, path, target)?;
                        continue;
                    }
                    h.set_size(size as u64);
                    h.set_mode(mode as u32 & 0o777);
                    tar.append_data(&mut h, path, blob.data())?;
                }
                _ => return Err("unsupported Git source member type".into()),
            }
        }
    }
    let mut file = tar.into_inner()?.finish()?;
    file.rewind()?;
    if database.is_some() {
        // SwiftPM checks out this object database directly. Apply the source archive
        // confinement checks before exposing it to the offline build.
        let checkout = tempfile::tempdir_in(work)?;
        extract_tar_stream(GzDecoder::new(&file), checkout.path(), None, true)?;
        file.rewind()?;
    }
    let mut hash = sha2::Sha256::new();
    let mut buffer = [0; 65536];
    loop {
        let count = file.read(&mut buffer)?;
        if count == 0 { break; }
        hash.update(&buffer[..count]);
    }
    file.rewind()?;
    Ok((file, DownloadReview { urls, sha256: super::hex(&hash.finalize()) }))
}

// Package.resolved is normally unavailable until the approved source is
// downloaded. For a known archive, include its exact lockfile pins in the
// first review. The actual lockfile still goes through Gate::approve.
pub(crate) fn planned_mirrors(name: &str, digest: &str) -> Result<Vec<Input>> {
    if name != "formula.mxcl.made.swift-sh" ||
        digest != "07f3c2d1215b82eb56ebfeb676b5e3860c23a828c14fd482c7c1935817f3220f" {
        return Ok(Vec::new());
    }
    let pins: std::collections::BTreeMap<String, String> =
        serde_json::from_str(include_str!("swift-sh-2.5.0.json"))?;
    pins.into_iter().map(|(url, pin)| Ok(Input::new(&discovery_url(&url)?, &pin))).collect()
}

pub(super) async fn swift_mirrors(
    file: &mut File,
    work: &Path,
    reviews: &mut Vec<DownloadReview>, gate: Option<&Gate>,
) -> Result<Vec<String>> {
    let dir = tempfile::tempdir_in(work)?;
    file.rewind()?;
    extract_tar_stream(GzDecoder::new(&*file), dir.path(), None, true)?;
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
    if let Some(gate) = gate {
        let inputs = pins.iter().map(|pin| {
            let remote = pin["location"].as_str().or_else(|| pin["repositoryURL"].as_str()).ok_or("missing SwiftPM repository")?;
            Ok(Input::new(&discovery_url(remote)?, pin["state"]["revision"].as_str().ok_or("missing SwiftPM pin")?))
        }).collect::<Result<Vec<_>>>()?;
        gate.approve(inputs)?;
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
        let (_, review) = snapshot(url, rev, work, Some(&db), gate).await?;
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
    #[tokio::test]
    #[ignore = "requires a public smart-HTTPS Git server"]
    async fn verified_pinned_snapshot() {
        let remote = std::env::var("IRNBRU_TEST_GIT_URL").unwrap();
        let revision = std::env::var("IRNBRU_TEST_GIT_REVISION").unwrap();
        let work = tempfile::tempdir().unwrap();
        let (file, review) = snapshot(&remote, &revision, work.path(), None, None).await.unwrap();
        assert_eq!(review.urls.first(), Some(&remote));
        let extract = tempfile::tempdir().unwrap();
        extract_tar_stream(GzDecoder::new(file), extract.path(), None, true).unwrap();
        assert!(extract.path().join("source").is_dir());
    }
    #[test]
    fn git_objects_bind_bytes_and_kind() {
        assert_eq!(super::super::hex(&object("blob", b"world\n", None).unwrap()), "cc628ccd10742baea8241c5924df992b5c019f71");
        assert_ne!(object("tree", b"world\n", None).unwrap(), object("blob", b"world\n", None).unwrap());
    }
}
