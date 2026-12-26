//! pkgx's HTTP → decompressor → tar pipeline, with verification before publication.
use super::{
    DownloadError, DownloadProgressCallback, MAX_DOWNLOAD_ATTEMPTS,
    auth::{TokenCache, fetch_download_response_internal, fetch_response_internal},
    single::{ChannelReader, http_client},
};
use crate::{
    extraction::{Extracted, extract_archive_from_reader},
    progress::InstallProgress,
};
use futures_util::StreamExt;
use sha2::{Digest, Sha256};
use std::{collections::HashMap, path::Path, sync::Arc, time::Duration};
use tokio::sync::{RwLock, Semaphore, mpsc};
use zb_core::Error;

#[derive(Clone)]
pub struct StreamingDownloader {
    client: reqwest::Client,
    public_archive: bool,
    tokens: TokenCache,
    mirror: Option<String>,
    cancelled: fn() -> bool,
    downloads: Arc<Semaphore>,
    limits: Option<crate::extraction::bounded::BottleLimits>,
}
impl Default for StreamingDownloader {
    fn default() -> Self {
        Self {
            // Keep backpressure from one extractor off other bottles’ connections.
            client: super::single::http_builder(false)
                .http1_only()
                .build()
                .expect("failed to build streaming HTTP client"),
            public_archive: false,
            tokens: Arc::new(RwLock::new(HashMap::new())),
            mirror: None,
            limits: None,
            cancelled: || false,
            downloads: Arc::new(Semaphore::new(Self::MAX_IN_FLIGHT)),
        }
    }
}
impl StreamingDownloader {
    /// Maximum simultaneous streaming downloads per shared registry client.
    pub const MAX_IN_FLIGHT: usize = 50;

    /// Vendor archives use anonymous HTTPS, including redirects. A cask origin
    /// cannot initiate the container registry's bearer-token exchange.
    pub fn public_archive() -> Self {
        Self { public_archive: true, client: http_client(true), ..Self::default() }
    }

    /// Fail closed on oversized or unsupported integrated bottles during extraction.
    pub fn with_bottle_limits(mut self) -> Self {
        self.limits = Some(Default::default());
        self
    }
    pub fn set_cancellation(&mut self, cancelled: fn() -> bool) {
        self.cancelled = cancelled;
    }
    async fn cancellation(&self) {
        while !(self.cancelled)() {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }
    fn cancelled_error() -> DownloadError {
        DownloadError::permanent(Error::NetworkFailure {
            message: "operation cancelled".into(),
        })
    }
    /// An explicit transport override, also used by local fixture servers. The
    /// privileged CLI never takes a mirror from the caller's environment.
    pub fn with_mirror(mut self, base: String) -> Self {
        self.mirror = Some(base);
        self
    }
    pub async fn prefetch_tokens(&self, urls: &[String]) {
        if self.mirror.is_none() {
            super::auth::prefetch_tokens(
                &self.client,
                &self.tokens,
                &super::auth::TokenEndpoint::known(),
                urls,
            )
            .await;
        }
    }
    /// HEAD shares the download client and registry token cache, without reading a bottle body.
    /// A server without usable HEAD support leaves the size unknown.
    pub async fn size(&self, url: &str, sha: &str) -> Option<u64> {
        let url = match &self.mirror {
            Some(base) => format!("{}/{}", base.trim_end_matches('/'), sha),
            None => url.to_owned(),
        };
        let response = tokio::time::timeout(
            Duration::from_secs(5),
            fetch_response_internal(&self.client, &self.tokens, &url, reqwest::Method::HEAD),
        )
        .await
        .ok()?
        .ok()?;
        response
            .headers()
            .get(reqwest::header::CONTENT_LENGTH)?
            .to_str()
            .ok()?
            .parse()
            .ok()
    }

    pub async fn extract(
        &self,
        url: &str,
        sha: &str,
        name: &str,
        progress: DownloadProgressCallback,
        parent: &Path,
    ) -> Result<tempfile::TempDir, Error> {
        let url = match &self.mirror {
            Some(base) => format!("{}/{}", base.trim_end_matches('/'), sha),
            None => url.to_owned(),
        };
        for attempt in 1..=MAX_DOWNLOAD_ATTEMPTS {
            if (self.cancelled)() {
                return Err(Self::cancelled_error().error);
            }
            match self.attempt(&url, sha, name, &progress, parent).await {
                Ok(dir) => return Ok(dir),
                Err(e) if e.transient && attempt < MAX_DOWNLOAD_ATTEMPTS => {
                    tokio::time::sleep(Duration::from_millis(250 << (attempt - 1))).await;
                }
                Err(e) => return Err(e.error),
            }
        }
        unreachable!()
    }
    async fn attempt(
        &self,
        url: &str,
        sha: &str,
        name: &str,
        progress: &DownloadProgressCallback,
        parent: &Path,
    ) -> Result<tempfile::TempDir, DownloadError> {
        let permit = tokio::select! {
            biased;
            _ = self.cancellation() => return Err(Self::cancelled_error()),
            permit = self.downloads.acquire() => permit.expect("download semaphore stays open"),
        };
        let response = tokio::select! {
            biased;
            _ = self.cancellation() => return Err(Self::cancelled_error()),
            result = async {
                if self.public_archive {
                    self.client.get(url).send().await.and_then(reqwest::Response::error_for_status)
                        .map_err(|error| DownloadError {
                            transient: error.status().is_none_or(|status| status.is_server_error()),
                            error: Error::NetworkFailure { message: error.to_string() },
                        })
                } else {
                    fetch_download_response_internal(&self.client, &self.tokens, url).await
                }
            } => result?,
        };
        let total_bytes = response.content_length();
        if self
            .limits
            .is_some_and(|limits| total_bytes.is_some_and(|size| size > limits.compressed))
        {
            return Err(DownloadError::permanent(Error::StoreCorruption {
                message: "bottle exceeds download size limit".into(),
            }));
        }
        progress(InstallProgress::DownloadStarted {
            name: name.into(),
            total_bytes,
        });
        let temp = tempfile::Builder::new()
            .prefix("pour-")
            .tempdir_in(parent)
            .map_err(|e| {
                DownloadError::permanent(Error::store("create extraction directory")(e))
            })?;
        // Bounded backpressure: never buffer a complete bottle in memory or on disk.
        let (sender, receiver) = mpsc::channel(4);
        let limits = self.limits;
        let cancelled = self.cancelled;
        let extraction = tokio::task::spawn_blocking(move || {
            let mut reader = ChannelReader {
                receiver,
                current: bytes::Bytes::new(),
            };
            if let Some(limits) = limits {
                crate::extraction::bounded::extract(&mut reader, temp.path(), limits, cancelled)?;
            } else if extract_archive_from_reader(&mut reader, temp.path())? != Extracted::Done {
                return Err(Error::StoreCorruption {
                    message: "bottle is not a streamable tar archive".into(),
                });
            }
            // Tar ends before the HTTP body can. Drain so the producer can hash
            // every byte, including compressed trailers and trailing padding.
            std::io::copy(&mut reader, &mut std::io::sink())
                .map_err(Error::store("drain bottle"))?;
            Ok(temp)
        });
        let mut stream = response.bytes_stream();
        let mut hash = Sha256::new();
        let mut downloaded = 0;
        let mut failure = None;
        loop {
            let chunk = tokio::select! {
                biased;
                _ = self.cancellation() => { failure = Some(Self::cancelled_error()); break; }
                chunk = stream.next() => chunk,
            };
            let Some(chunk) = chunk else { break };
            let chunk = match chunk {
                Ok(chunk) => chunk,
                Err(e) => {
                    failure = Some(DownloadError::transient(Error::network("read bottle")(e)));
                    break;
                }
            };
            downloaded += chunk.len() as u64;
            if self
                .limits
                .is_some_and(|limits| downloaded > limits.compressed)
            {
                failure = Some(DownloadError::permanent(Error::StoreCorruption {
                    message: "bottle exceeds download size limit".into(),
                }));
                break;
            }
            hash.update(&chunk);
            let sent = tokio::select! {
                biased;
                _ = self.cancellation() => { failure = Some(Self::cancelled_error()); break; }
                result = sender.send(chunk) => result,
            };
            if sent.is_err() {
                break;
            }
            progress(InstallProgress::DownloadProgress {
                name: name.into(),
                downloaded,
                total_bytes,
            });
        }
        drop(stream);
        drop(permit);
        drop(sender);
        // Always join, including on failure, before a retry or releasing the lock.
        let extracted = extraction
            .await
            .map_err(|e| DownloadError::permanent(Error::store("extraction task failed")(e)))?;
        if let Some(error) = failure {
            return Err(error);
        }
        let temp = extracted.map_err(DownloadError::permanent)?;
        let actual = crate::checksum::sha256_hex(hash);
        if actual != sha {
            return Err(DownloadError::transient(Error::ChecksumMismatch {
                expected: sha.into(),
                actual,
            }));
        }
        progress(InstallProgress::DownloadCompleted {
            name: name.into(),
            total_bytes: downloaded,
        });
        Ok(temp)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, Write};
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};

    #[tokio::test]
    async fn sizes_use_head_and_preserve_method_through_authentication() {
        use wiremock::matchers::{header_exists, path};
        let server = MockServer::start().await;
        Mock::given(method("HEAD")).and(path("/bottle"))
            .respond_with(ResponseTemplate::new(401).insert_header("WWW-Authenticate",
                format!("Bearer realm=\"{}/token\",service=\"test\",scope=\"repository:homebrew/core/test:pull\"", server.uri())))
            .expect(1).mount(&server).await;
        Mock::given(method("HEAD"))
            .and(path("/bottle"))
            .and(header_exists("authorization"))
            .respond_with(ResponseTemplate::new(200).insert_header("Content-Length", "12345"))
            .with_priority(1)
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/token"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(serde_json::json!({"token":"fixture"})),
            )
            .expect(1)
            .mount(&server)
            .await;
        let downloader = StreamingDownloader::default();
        assert_eq!(
            downloader
                .size(&format!("{}/bottle", server.uri()), "unused")
                .await,
            Some(12345)
        );
        Mock::given(method("HEAD"))
            .and(path("/unsupported"))
            .respond_with(ResponseTemplate::new(405))
            .mount(&server)
            .await;
        assert_eq!(
            downloader
                .size(&format!("{}/unsupported", server.uri()), "unused")
                .await,
            None
        );
    }

    fn read_request(connection: &mut std::net::TcpStream) {
        let mut reader = std::io::BufReader::new(connection);
        loop {
            let mut line = String::new();
            assert!(reader.read_line(&mut line).unwrap() > 0);
            if line == "\r\n" {
                break;
            }
        }
    }

    fn bottle() -> Vec<u8> {
        let encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::none());
        let mut tar = tar::Builder::new(encoder);
        for (path, size) in [("first", 16_384), ("second", 262_144)] {
            let mut header = tar::Header::new_gnu();
            header.set_size(size);
            header.set_mode(0o644);
            header.set_cksum();
            tar.append_data(&mut header, path, &vec![42; size as usize][..])
                .unwrap();
        }
        tar.into_inner().unwrap().finish().unwrap()
    }
    fn sha(bytes: &[u8]) -> String {
        crate::checksum::sha256_hex(Sha256::new_with_prefix(bytes))
    }
    fn progress() -> DownloadProgressCallback {
        Arc::new(|_| {})
    }

    #[tokio::test]
    async fn a_slow_batch_fills_but_never_exceeds_the_streaming_window() {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_delay(Duration::from_secs(30)))
            .mount(&server)
            .await;
        let parent = tempfile::tempdir().unwrap();
        let downloader = StreamingDownloader::default().with_bottle_limits();
        let url = server.uri();
        // Hold every response until the first 50 requests reach the server.
        // Dropping the batch must release both running and queued work.
        let jobs = futures_util::future::join_all((0..51).map(|_| {
            downloader.extract(&url, "unused", "fixture", progress(), parent.path())
        }));
        tokio::select! {
            _ = jobs => panic!("downloads finished before responses were sent"),
            _ = tokio::time::sleep(Duration::from_secs(5)) => panic!("streaming window did not fill"),
            _ = async {
                while server.received_requests().await.unwrap().len() < 50 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
                assert_eq!(downloader.downloads.available_permits(), 0);
                assert_eq!(server.received_requests().await.unwrap().len(), 50);
            } => {}
        }
        assert_eq!(downloader.downloads.available_permits(), 50);
        assert!(parent.path().read_dir().unwrap().next().is_none());
    }

    #[tokio::test]
    async fn downloads_queue_at_the_limit_and_release_slots_after_completion() {
        let server = MockServer::start().await;
        let body = bottle();
        let checksum = sha(&body);
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(body))
            .expect(2)
            .mount(&server)
            .await;
        let parent = tempfile::tempdir().unwrap();
        let downloader = StreamingDownloader::default();
        let reserved = downloader.downloads.acquire_many(49).await.unwrap();
        let last_slot = downloader.downloads.acquire().await.unwrap();
        let url = server.uri();
        let jobs = (0..2)
            .map(|_| downloader.extract(&url, &checksum, "fixture", progress(), parent.path()));
        let jobs = futures_util::future::join_all(jobs);
        tokio::pin!(jobs);
        assert!(
            tokio::time::timeout(Duration::from_millis(50), &mut jobs)
                .await
                .is_err()
        );
        assert!(server.received_requests().await.unwrap().is_empty());
        // Leave one slot: the second transfer must wait for the first to finish.
        drop(last_slot);
        let results = tokio::time::timeout(Duration::from_secs(5), jobs)
            .await
            .expect("completed transfers must release their slots");
        assert!(results.iter().all(Result::is_ok));
        assert_eq!(downloader.downloads.available_permits(), 1);
        drop(reserved);
        assert_eq!(downloader.downloads.available_permits(), 50);
    }

    #[tokio::test]
    async fn cancellation_wakes_downloads_waiting_for_a_slot() {
        let downloader = StreamingDownloader {
            cancelled: || true,
            ..Default::default()
        };
        let _reserved = downloader.downloads.acquire_many(50).await.unwrap();
        let parent = tempfile::tempdir().unwrap();
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            downloader.attempt(
                "http://127.0.0.1:1",
                "unused",
                "fixture",
                &progress(),
                parent.path(),
            ),
        )
        .await
        .expect("cancellation must not wait for a download slot");
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn extracts_before_download_finishes_without_content_length_or_tarball_cache() {
        let parent = tempfile::tempdir().unwrap();
        let body = bottle();
        let checksum = sha(&body);
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let directory = parent.path().to_owned();
        let server = std::thread::spawn(move || {
            let (mut connection, _) = listener.accept().unwrap();
            read_request(&mut connection);
            connection
                .write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n")
                .unwrap();
            connection.write_all(&body[..65_536]).unwrap();
            let deadline = std::time::Instant::now() + Duration::from_secs(5);
            loop {
                let extracted = std::fs::read_dir(&directory).unwrap().any(|entry| {
                    entry
                        .unwrap()
                        .path()
                        .join("first")
                        .metadata()
                        .is_ok_and(|m| m.len() == 16_384)
                });
                if extracted {
                    break;
                }
                assert!(
                    std::time::Instant::now() < deadline,
                    "extractor waited for full download"
                );
                std::thread::sleep(Duration::from_millis(10));
            }
            connection.write_all(&body[65_536..]).unwrap();
        });
        let extracted = StreamingDownloader::default()
            .extract(&url, &checksum, "fixture", progress(), parent.path())
            .await
            .unwrap();
        server.join().unwrap();
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 1);
        assert_eq!(
            std::fs::read(extracted.path().join("second"))
                .unwrap()
                .len(),
            262_144
        );
        drop(extracted);
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }

    #[tokio::test]
    async fn truncated_response_retries_into_a_fresh_directory() {
        let body = bottle();
        let checksum = sha(&body);
        let parent = tempfile::tempdir().unwrap();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let directory = parent.path().to_owned();
        let server = std::thread::spawn(move || {
            for attempt in 0..2 {
                let (mut connection, _) = listener.accept().unwrap();
                read_request(&mut connection);
                if attempt == 1 {
                    assert_eq!(
                        std::fs::read_dir(&directory).unwrap().count(),
                        0,
                        "retry started before failed extraction was discarded"
                    );
                }
                write!(
                    connection,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                )
                .unwrap();
                connection
                    .write_all(if attempt == 0 { &body[..65_536] } else { &body })
                    .unwrap();
            }
        });
        let extracted = StreamingDownloader::default()
            .extract(&url, &checksum, "fixture", progress(), parent.path())
            .await
            .unwrap();
        server.join().unwrap();
        assert_eq!(
            std::fs::read(extracted.path().join("second"))
                .unwrap()
                .len(),
            262_144
        );
        drop(extracted);
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }

    #[tokio::test]
    async fn checksum_failure_discards_every_attempt() {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(bottle()))
            .expect(3)
            .mount(&server)
            .await;
        let parent = tempfile::tempdir().unwrap();
        let result = StreamingDownloader::default()
            .extract(
                &server.uri(),
                &"0".repeat(64),
                "fixture",
                progress(),
                parent.path(),
            )
            .await;
        assert!(matches!(result, Err(Error::ChecksumMismatch { .. })));
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }

    #[tokio::test]
    async fn bounded_extraction_failure_is_permanent_and_cleans_staging() {
        let server = MockServer::start().await;
        let body = bottle();
        let checksum = sha(&body);
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(body))
            .expect(1)
            .mount(&server)
            .await;
        let parent = tempfile::tempdir().unwrap();
        let mut downloader = StreamingDownloader::default().with_bottle_limits();
        downloader.limits.as_mut().unwrap().file = 1;
        let result = downloader
            .extract(
                &server.uri(),
                &checksum,
                "fixture",
                progress(),
                parent.path(),
            )
            .await;
        let error = result.unwrap_err().to_string();
        assert!(error.contains("bottle entry \"first\" is 16384 bytes; limit is 1 bytes"), "{error}");
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }

    #[tokio::test]
    async fn enforces_download_budget_with_and_without_content_length() {
        for content_length in [true, false] {
            let parent = tempfile::tempdir().unwrap();
            let body = bottle();
            let checksum = sha(&body);
            let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            let url = format!("http://{}", listener.local_addr().unwrap());
            let server = std::thread::spawn(move || {
                let (mut connection, _) = listener.accept().unwrap();
                read_request(&mut connection);
                write!(connection, "HTTP/1.1 200 OK\r\nConnection: close\r\n").unwrap();
                if content_length {
                    write!(connection, "Content-Length: {}\r\n", body.len()).unwrap();
                }
                connection.write_all(b"\r\n").unwrap();
                // The client may close as soon as it sees the advertised length.
                let _ = connection.write_all(&body);
            });
            let mut downloader = StreamingDownloader::default().with_bottle_limits();
            downloader.limits.as_mut().unwrap().compressed = 1024;
            let result = tokio::time::timeout(
                Duration::from_secs(5),
                downloader.extract(&url, &checksum, "fixture", progress(), parent.path()),
            )
            .await
            .unwrap();
            server.join().unwrap();
            assert!(
                result
                    .unwrap_err()
                    .to_string()
                    .contains("download size limit")
            );
            assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
        }
    }

    #[tokio::test]
    async fn malformed_archive_fails_without_fallback_or_leftovers() {
        let server = MockServer::start().await;
        let body = b"not a gzip tar archive";
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(body))
            .expect(1)
            .mount(&server)
            .await;
        let parent = tempfile::tempdir().unwrap();
        assert!(
            StreamingDownloader::default()
                .extract(
                    &server.uri(),
                    &sha(body),
                    "fixture",
                    progress(),
                    parent.path()
                )
                .await
                .is_err()
        );
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }
}
