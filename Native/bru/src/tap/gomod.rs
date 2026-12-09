// Materialize a private file:// module proxy from the checksummed source's go.sum.
// Go rechecks h1 hashes when consuming the proxy in the networkless build.
use super::homebrew::{DownloadReview, reviewed_response};
use crate::{Result, preparation::hash};
use base64::{Engine, engine::general_purpose::STANDARD};
use futures::{StreamExt, TryStreamExt};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    io::{Cursor, Read},
    path::Path,
};

fn escape(value: &str) -> String {
    let mut encoded = String::new();
    for c in value.chars() {
        if c.is_ascii_uppercase() {
            encoded.push('!');
        }
        encoded.push(c.to_ascii_lowercase());
    }
    encoded
}

fn hash_zip(bytes: &[u8], expanded: &mut u64) -> Result<String> {
    let mut zip = zip::ZipArchive::new(Cursor::new(bytes))?;
    if zip.len() > super::homebrew::MAX_ARCHIVE_MEMBERS {
        return Err("Go module member budget exceeded".into());
    }
    let mut entries = BTreeMap::new();
    for i in 0..zip.len() {
        let mut member = zip.by_index(i)?;
        let name = member.name()?.into_owned();
        if !crate::preparation::safe_path(name.trim_end_matches('/')) {
            return Err("invalid Go module path".into());
        }
        let remaining = (64u64 << 30)
            .checked_sub(*expanded)
            .ok_or("expanded module budget exceeded")?;
        if member.size() > remaining {
            return Err("expanded module budget exceeded".into());
        }
        let mut digest = Sha256::new();
        let mut buffer = [0; 65536];
        let size = member.size();
        let mut reader = member.by_ref().take(size.saturating_add(1));
        let mut count = 0;
        loop {
            let n = reader.read(&mut buffer)?;
            if n == 0 {
                break;
            }
            digest.update(&buffer[..n]);
            count += n as u64;
        }
        if count != member.size()
            || entries
                .insert(name, super::hex(&digest.finalize()))
                .is_some()
        {
            return Err("invalid Go module member".into());
        }
        *expanded += count;
    }
    let mut sum = Sha256::new();
    for (name, digest) in entries {
        sum.update(format!("{digest}  {name}\n"));
    }
    Ok(STANDARD.encode(sum.finalize()))
}

pub(super) fn module_root<'a>(tree: &Path, cwd: &'a Path) -> Option<&'a Path> {
    cwd.ancestors().take_while(|p| p.starts_with(tree)).find(|p| p.join("go.mod").is_file())
}

pub(super) fn prefetch(source: &Path, job: &Path, reviews: &mut Vec<DownloadReview>, gate: Option<&super::review::Gate>) -> Result<()> {
    if source.join("vendor/modules.txt").is_file() || !source.join("go.sum").exists() {
        return Ok(());
    }
    let mut sums = String::new();
    fs::File::open(source.join("go.sum"))?
        .take(128 * 1024 + 1)
        .read_to_string(&mut sums)?;
    if sums.len() > 128 * 1024 {
        return Err("oversized go.sum".into());
    }
    let mut inputs = BTreeMap::new();
    for line in sums.lines() {
        let fields: Vec<_> = line.split_whitespace().collect();
        let [module, version, integrity] = fields.as_slice() else {
            return Err("invalid go.sum".into());
        };
        let (version, ext) = version
            .strip_suffix("/go.mod")
            .map_or((*version, "zip"), |v| (v, "mod"));
        let valid = |s: &str| {
            !s.is_empty()
                && s != "."
                && s != ".."
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b".-_+".contains(&b))
        };
        if !module.split('/').all(valid) || !valid(version) || !version.starts_with('v') {
            return Err("invalid Go module coordinates".into());
        }
        let stem = format!("{}/@v/{}", escape(module), escape(version));
        let key = format!("{stem}.{ext}");
        if inputs
            .insert(
                key,
                (
                    version,
                    integrity
                        .strip_prefix("h1:")
                        .ok_or("unsupported Go module digest")?,
                ),
            )
            .is_some()
        {
            return Err("duplicate Go module checksum".into());
        }
    }
    if reviews.len() + inputs.len() > 8192 {
        return Err("Go dependency review exceeds download limit".into());
    }
    if let Some(gate) = gate {
        gate.approve(inputs.iter().map(|(key, (_, hash))| Ok(super::review::Input::new(
            &reqwest::Url::parse(&format!("https://proxy.golang.org/{key}"))?, &format!("h1:{hash}"))))
            .collect::<Result<Vec<_>>>()?)?;
    }
    let mirror = job.join("go-proxy");
    fs::create_dir_all(&mirror)?;
    let result = std::thread::scope(|scope| {
        scope
            .spawn(|| -> std::result::Result<_, String> {
                let rt = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .map_err(|e| e.to_string())?;
                rt.block_on(async {
                    let mut compressed = 0;
                    let mut expanded = 0;
                    let mut evidence = Vec::new();
                    let mut stream = futures::stream::iter(inputs.into_iter().map(
                        |(key, (version, expected))| async move {
                            let url =
                                reqwest::Url::parse(&format!("https://proxy.golang.org/{key}"))?;
                            let (mut response, urls) = reviewed_response(url, &format!("h1:{expected}"), gate).await?;
                            let mut bytes = Vec::new();
                            while let Some(chunk) = response.chunk().await? {
                                if bytes.len() + chunk.len() > 512 << 20 {
                                    return Err("oversized Go module download".into());
                                }
                                bytes.extend_from_slice(&chunk);
                            }
                            Ok::<_, Box<dyn std::error::Error>>((
                                key, version, expected, urls, bytes,
                            ))
                        },
                    ))
                    .buffered(4);
                    while let Some((key, version, expected, urls, bytes)) =
                        stream.try_next().await?
                    {
                        compressed += bytes.len();
                        if compressed > 16usize << 30 {
                            return Err("Go proxy download budget exceeded".into());
                        }
                        let actual = if key.ends_with(".mod") {
                            STANDARD.encode(Sha256::digest(format!("{}  go.mod\n", hash(&bytes))))
                        } else {
                            hash_zip(&bytes, &mut expanded)?
                        };
                        if actual != expected {
                            return Err(format!("go.sum mismatch for {key}").into());
                        }
                        let dest = mirror.join(&key);
                        fs::create_dir_all(dest.parent().unwrap())?;
                        fs::write(
                            dest.with_extension("info"),
                            serde_json::to_vec(&serde_json::json!({"Version":version}))?,
                        )?;
                        fs::write(dest, &bytes)?;
                        evidence.push(DownloadReview {
                            urls,
                            sha256: hash(&bytes),
                        });
                    }
                    Ok::<_, Box<dyn std::error::Error>>(evidence)
                })
                .map_err(|e| e.to_string())
            })
            .join()
            .map_err(|_| "Go module download worker terminated")
    })??;
    reviews.extend(result);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_enclosing_module_only_inside_the_archive() {
        let tmp = tempfile::tempdir().unwrap();
        let tree = tmp.path().join("tree");
        let module = tree.join("src");
        fs::create_dir_all(&module).unwrap();
        fs::write(tmp.path().join("go.mod"), "").unwrap();
        fs::write(module.join("go.mod"), "").unwrap();
        assert_eq!(module_root(&tree, &module.join("cmd")), Some(module.as_path()));
        assert_eq!(module_root(&tree, &tree), None);
    }

    #[test]
    fn module_digest_uses_sorted_file_names_and_content_digests() {
        use std::io::Write;
        assert_eq!(escape("example.org/Some/DB"), "example.org/!some/!d!b");
        let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
        for (name, body) in [("b", "world"), ("a", "hello")] {
            zip.start_file(format!("example.org/m@v1.0.0/{name}"), zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(body.as_bytes()).unwrap();
        }
        let zip = zip.finish().unwrap().into_inner();
        let mut expanded = 0;
        assert_eq!(hash_zip(&zip, &mut expanded).unwrap(), "TsYesvBapjDkSoTvnFa0TPt4fY9rmfRcg0hrXri8WEA=");
        assert_eq!(expanded, 10);
        assert!(hash_zip(&zip, &mut (64 << 30)).is_err());
    }
}
