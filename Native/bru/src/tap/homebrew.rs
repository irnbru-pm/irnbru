//! File-only vendor formulae. The network worker never evaluates Ruby and the
//! two Ruby processes have no network, approval descriptor or live prefix.
use super::review::{Gate, Input};
use super::{
    completion::{self, Runner, SHELLS},
    runtime::Runtime,
};
use crate::{
    Result,
    catalog::{Package, PackageSource, component},
    preparation::hash,
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs::{self, File},
    io::{Read, Seek, Write},
    os::unix::{
        fs::{MetadataExt, PermissionsExt},
        process::CommandExt,
    },
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

const MAX_DOWNLOAD_BYTES: u64 = 512 << 20;
pub(super) const MAX_EXPANDED_BYTES: u64 = 128 << 30;
pub(super) const MAX_ARCHIVE_MEMBERS: usize = 1_000_000;
pub(super) const MAX_PATH_DEPTH: usize = 512;

// Each job prestarts eight children. Leave over 128 of PackageWorker.c's
// 512 process slots for the worker and subprocesses used during builds.
const MAX_FORMULA_JOBS: usize = 47;
const DEPENDENCY_JOBS: usize = 3;

pub fn store_name(qualified: &str) -> Option<String> {
    let parts: Vec<_> = qualified.split('/').collect();
    if parts.len() != 3 { return None; }
    let (base, version) = parts[2].split_once('@').unwrap_or((parts[2], ""));
    if parts[2].contains('@') && !version.split('.').all(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())) {
        return None;
    }
    if ![parts[0], parts[1], base].iter().all(|s| {
            s.as_bytes().first().is_some_and(u8::is_ascii_alphanumeric)
                && s.bytes()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-')
        })
    {
        return None;
    }
    let store = format!("formula.{}", parts.join("."));
    (store.len() <= 128).then_some(store)
}

pub fn qualified(store: &str) -> Option<String> {
    let name = store.strip_prefix("formula.")?.replacen('.', "/", 2);
    (store_name(&name).as_deref() == Some(store)).then_some(name)
}

struct Interpreter {
    child: Child,
    stdout: File,
    stderr: File,
    timeout: Duration,
}
impl Drop for Interpreter {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
impl Interpreter {
    fn start(runtime: &Runtime, job: &Path, store: &str, phase: &str) -> Result<Self> {
        let resources = runtime.library.parent().unwrap();
        let extension = resources.with_file_name("Frameworks").join("fiddle.bundle");
        let mut profile = include_str!("resolve.sb").to_owned();
        profile.push_str(r#"(allow file-read-data (subpath (param "TAP_TREE")))"#);
        // SIGKILL rules exclude the permitted destinations explicitly. A later
        // allow alone does not cancel the signal on all Seatbelt versions.
        let outside = if phase == "install" {
            r#"(require-not (require-any (subpath (param "KEG")) (subpath (param "GOPATH")) (subpath (param "ARCHIVE")) (subpath (param "REQUESTS")) (subpath (param "NPM_RESULT"))))"#
        } else {
            ""
        };
        profile.push_str(&format!("\n(deny file-write-create file-write-unlink {outside} (with send-signal SIGKILL))\n(deny file-write* (require-all (vnode-type REGULAR-FILE) {outside}) (with send-signal SIGKILL))\n(deny network-outbound (remote ip) (with send-signal SIGKILL))"));
        profile.push_str("\n(allow file-read-data (subpath (param \"RES\")))\n(allow file-read* file-map-executable (literal (param \"FIDDLE\")))");
        if phase == "install" {
            profile.push_str(r#"(allow file-read-data file-write* (subpath (param "GOPATH")))"#);
            profile.push_str(r#"(allow file-read* (subpath (param "BUILD_TREE")) (subpath (param "BUILD_PREFIX")))"#);
            profile.push_str(r#"(allow file-read* file-write* (subpath (param "NPM_RESULT")))"#);
            profile.push_str(r#"(allow file-read-data (subpath (param "TOOL_OUTPUT"))) (allow file-write-data (subpath (param "REQUESTS")))"#);
            profile.push_str("\n(allow file-read-data (subpath (param \"ANSWERS\")))\n(allow file-write-create (subpath (param \"REQUESTS\")))");
            profile.push_str("\n(allow file-read-data file-write* (subpath (param \"ARCHIVE\")) (subpath (param \"KEG\")))\n(deny file-write-setugid (with send-signal SIGKILL))");
        }
        let mut cmd = Command::new("/usr/bin/sandbox-exec");
        for (key, path) in [
            ("BUILD_PREFIX",job.join("build-work/prefix")),
            ("BUILD_TREE", job.join("build-work/tree")),
            ("NPM_RESULT", job.join("npm-result")),
            ("TAP_TREE", job.join("tap-tree")),
            ("RUBY", runtime.binary.clone()),
            ("RUBY_STDLIB", runtime.library.clone()),
            ("RES", resources.to_owned()),
            ("FIDDLE", extension),
            ("ARCHIVE", job.join("archive")),
            ("GOPATH", job.join("gopath")),
            ("KEG", job.join("keg")),
            ("ANSWERS", job.join("answers")),
            ("TOOL_OUTPUT", job.join("tool-output")),
            ("REQUESTS", job.join("requests")),
        ] {
            cmd.arg("-D").arg(format!("{key}={}", path.display()));
        }
        let mac = Command::new("/usr/bin/sw_vers")
            .env_clear()
            .arg("-productVersion")
            .output()?;
        if !mac.status.success() {
            return Err("cannot identify macOS release".into());
        }
        // Snapshot the selected full Xcode before the worker is confined. The
        // formula receives only its version and cannot launch developer tools.
        let xcode = if phase == "resolve" {
            Command::new("/usr/bin/xcodebuild")
                .env_clear()
                .arg("-version")
                .output()
                .ok()
                .filter(|out| out.status.success())
                .and_then(|out| String::from_utf8(out.stdout).ok())
                .and_then(|out| {
                    out.lines()
                        .find_map(|line| line.strip_prefix("Xcode ").map(str::to_owned))
                })
                .filter(|version| {
                    version
                        .split('.')
                        .all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
                })
        } else {
            None
        };
        {
            cmd.arg("-p")
                .arg(profile)
                .arg(&runtime.binary)
                .arg("--disable=gems,rubyopt")
                .arg("-EUTF-8")
                .arg("-I")
                .arg(&runtime.library)
                .arg("-I")
                .arg(&runtime.arch_library)
                .arg("-e")
                .arg(include_str!("homebrew.rb"))
                .arg(resources)
                .arg(job)
                .arg(store)
                .arg(std::str::from_utf8(&mac.stdout)?.trim())
                .arg(phase)
                .arg(xcode.unwrap_or_default());
        }
        Self::spawn(cmd, job, phase)
    }

    fn spawn(mut cmd: Command, job: &Path, phase: &str) -> Result<Self> {
        let stdout = tempfile::tempfile_in(job)?;
        let stderr = tempfile::tempfile_in(job)?;
        cmd.env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", "/var/empty")
            .current_dir("/")
            .stdin(Stdio::piped())
            .stdout(if matches!(phase, "resolve" | "build") { Stdio::from(stdout.try_clone()?) } else { Stdio::null() })
            .stderr(stderr.try_clone()?);
        if phase == "npm" {
            let work = job.join("npm-work");
            cmd.env("HOME", &work).env("TMPDIR", &work).env("NODE_DISABLE_COMPILE_CACHE","1")
                .env("OPENSSL_CONF","/dev/null").env("npm_config_userconfig","/dev/null")
                .env("npm_config_globalconfig",work.join("empty.npmrc")).env("PATH","/var/empty");
        }
        let cpu_seconds = if phase == "resolve" { 120 } else { 6 * 3600 };
        unsafe {
            let file_limit = if phase == "resolve" {
                8 << 20
            } else {
                zb_io::extraction::MAX_BOTTLE_FILE_BYTES
            };
            cmd.pre_exec(move || {
                for fd in 3..libc::getdtablesize() {
                    libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
                }
                for (kind, limit) in [(libc::RLIMIT_CPU, cpu_seconds), (libc::RLIMIT_FSIZE, file_limit)] {
                    if libc::setrlimit(
                        kind,
                        &libc::rlimit {
                            rlim_cur: limit,
                            rlim_max: limit,
                        },
                    ) != 0
                    {
                        return Err(std::io::Error::last_os_error());
                    }
                }
                Ok(())
            });
        }
        Ok(Self {
            child: cmd.spawn()?,
            timeout: Duration::from_secs(if phase == "resolve" { 300 } else { 6 * 3600 }),
            stdout,
            stderr,
        })
    }

    fn evaluate(
        mut self,
        store: &str,
        source: &str,
        source_path: &str,
        poll: impl FnMut() -> Result<()>,
    ) -> Result<Vec<u8>> {
        self.run(
            json!({"store":store,"source":source, "path":source_path}),
            poll,
        )?;
        self.stdout.rewind()?;
        let mut bytes = Vec::new();
        Read::by_ref(&mut self.stdout).take(8 * 1024 * 1024 + 1).read_to_end(&mut bytes)?;
        if bytes.len() > 8 * 1024 * 1024 { return Err("formula metadata exceeds 8 MiB".into()); }
        Ok(bytes)
    }
    fn run(&mut self, input: Value, mut poll: impl FnMut() -> Result<()>) -> Result<()> {
        let mut pipe = self.child.stdin.take().unwrap();
        pipe.write_all(&serde_json::to_vec(&input)?)?;
        drop(pipe);
        let start = Instant::now();
        let status = loop {
            if let Some(status) = self.child.try_wait()? {
                break status;
            }
            poll()?;
            if start.elapsed() > self.timeout {
                return Err("formula evaluation timed out".into());
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        if !status.success() {
            self.stderr.rewind()?;
            let mut diagnostic = String::new();
            Read::by_ref(&mut self.stderr)
                .take(2048)
                .read_to_string(&mut diagnostic)?;
            return Err(
                format!("sandboxed formula failed ({status}): {}", diagnostic.trim()).into(),
            );
        }
        Ok(())
    }
}

pub struct Job {
    root: tempfile::TempDir,
    resolve: Option<Interpreter>,
    install: Option<Interpreter>,
    source: String,
    approved_hook: Option<String>,
    uses_keg_alias: bool,
    gate: Option<Gate>,
    source_url: String,
    source_path: String,
    name: String,
    python: Option<Interpreter>,
    npm: Option<Interpreter>,
    builder: Option<Interpreter>,
    completions: BTreeMap<&'static str, Runner>,
}
#[derive(Default)]
pub struct Jobs {
    pub replay_revision: Option<String>,
    pub review_downloads: bool,
    pub batch: bool,
    pub(crate) resolving: Option<String>,
    download_review_index: std::sync::Arc<std::sync::atomic::AtomicUsize>,
    pub review_inputs: bool,
    pub(crate) known: BTreeMap<String, Vec<Input>>,
    pub(crate) reviewed_sizes: BTreeMap<(String, String), u64>,
    pub selected_hooks: std::collections::BTreeSet<String>,
    pub replay_pins: BTreeMap<String, String>,
    spares: Vec<Job>,
    jobs: BTreeMap<String, Job>,
    runtime: Option<Runtime>,
}
impl Jobs {
    pub(crate) fn source(&self, name: &str) -> Option<&str> { self.jobs.get(name).map(|job| job.source.as_str()) }

    pub fn start(&mut self, output: &Path, store: &str) -> Result<()> {
        if self.jobs.contains_key(store) {
            return Ok(());
        }
        if self.jobs.len() >= MAX_FORMULA_JOBS - DEPENDENCY_JOBS {
            return Err("too many formula runtimes in one transaction".into());
        }
        let name = qualified(store)
            .ok_or("invalid formula store")?
            .rsplit('/')
            .next()
            .unwrap()
            .to_owned();
        let mut job = self.spawn_job(output, store)?;
        job.source_path = format!("{name}.rb");
        job.name = name;
        self.jobs.insert(store.to_owned(), job);
        Ok(())
    }

    fn spawn_job(&mut self, output: &Path, store: &str) -> Result<Job> {
        let parent = std::path::absolute(output)?
            .parent()
            .ok_or("missing job parent")?
            .canonicalize()?;
        let runtime = match &self.runtime {
            Some(r) => r,
            None => self.runtime.insert(Runtime::open_in(&parent)?),
        };
        let root = tempfile::Builder::new()
            .permissions(fs::Permissions::from_mode(0o700))
            .tempdir_in(&parent)?;
        let resolve = Interpreter::start(runtime, root.path(), store, "resolve")?;
        let install = Interpreter::start(runtime, root.path(), store, "install")?;
        let mut completions = BTreeMap::new();
        for dir in [
            "vendor",
            "answers",
            "requests",
            "tool-output",
            "build-work",
            "npm-work",
            "npm-replies",
            "python-work",
            "python-inputs",
            "git-inputs",
        ] {
            fs::create_dir(root.path().join(dir))?;
        }
        for shell in SHELLS {
            fs::create_dir(root.path().join("tool-output").join(shell))?;
            completions.insert(shell, Runner::invocation(root.path(), shell)?);
        }
        Ok(Job {
            builder: {
                let mut cmd = Command::new(std::env::current_exe()?);
                cmd.arg("--tap-build").arg(root.path()).arg(parent.join(output.file_name().ok_or("missing output name")?))
                    .arg(runtime.library.parent().unwrap().join("brew/Library/Homebrew/cmake/trap_fetchcontent_provider.cmake"));
                Some(Interpreter::spawn(cmd, root.path(), "build")?)
            },
            npm: {
                let mut cmd = Command::new(std::env::current_exe()?);
                cmd.arg("--tap-npm").arg(root.path()).arg(parent.join(output.file_name().ok_or("missing output name")?));
                Some(Interpreter::spawn(cmd, root.path(), "npm")?)
            },
            python: {
                let mut cmd = Command::new(std::env::current_exe()?);
                cmd.arg("--tap-python").arg(root.path()).arg(parent.join(output.file_name().ok_or("missing output name")?))
                    .arg(runtime.library.parent().unwrap().join("python"));
                Some(Interpreter::spawn(cmd, root.path(), "python")?)
            },
            root,
            name: String::new(),
            completions,
            resolve: Some(resolve),
            install: Some(install),
            source: String::new(),
            approved_hook: None,
            uses_keg_alias: false,
            gate: None,
            source_url: String::new(),
            source_path: String::new(),
        })
    }
    // All child processes must exist before the network worker enters Seatbelt.
    pub fn reserve_dependencies(&mut self, output: &Path) -> Result<()> {
        if !self.jobs.is_empty() {
            for _ in 0..DEPENDENCY_JOBS {
                let job = self.spawn_job(output, "")?;
                self.spares.push(job);
            }
        }
        Ok(())
    }
    pub async fn resolve(&mut self, catalog: &mut crate::catalog::Catalog) -> Result<()> {
        let mut pending = self.jobs.keys().cloned().collect::<Vec<_>>();
        let mut heads = BTreeMap::new();
        if let Some(rev) = self.replay_revision.clone() {
            let root = qualified(&pending[0]).ok_or("invalid replay root")?;
            self.replay_pins
                .insert(root.rsplit_once('/').unwrap().0.into(), rev);
        }
        while let Some(store) = pending.pop() {
            self.resolving = Some(store.clone());
            let job = self.jobs.get_mut(&store).unwrap();
            let name = qualified(&store).ok_or("invalid formula identity")?;
            let parts: Vec<_> = name.split('/').collect();
            let repo = format!("{}/homebrew-{}", parts[0], parts[1]);
            let tap = name.rsplit_once('/').unwrap().0;
            let (canonical, rev) = if self.batch || self.replay_revision.is_some() {
                (
                    repo,
                    self.replay_pins
                        .get(tap)
                        .ok_or_else(|| format!("missing replay pin for {tap}"))?
                        .clone(),
                )
            } else {
                if !heads.contains_key(&repo) {
                    heads.insert(repo.clone(), catalog.tap_head(&repo).await?);
                }
                heads[&repo].clone()
            };
            let (path, source) =
                formula_inputs(catalog, &canonical, &rev, parts[2], job.root.path()).await?;
            job.source_url = format!("https://github.com/{canonical}/blob/{rev}/{path}");
            job.source_path = path;
            job.source = source;
            let mut package = job.package(&store, &rev)?;
            // A bare name selects core first. Only the requesting tap's pinned
            // snapshot is eligible as a fallback.
            let tree = job.root.path().join("tap-tree");
            for dep in &mut package.formula.dependencies {
                if qualified(dep).is_none()
                    && formula_paths(dep).iter().any(|path| tree.join(path).is_file())
                    && catalog.find(dep).await?.is_none()
                {
                    *dep = store_name(&format!("{tap}/{dep}")).ok_or("invalid same-tap dependency")?;
                }
            }
            if !package.formula.dependencies.is_empty() {
                package.metadata["dependencies"] = json!(package.formula.dependencies);
            }
            super::build_dependencies::resolve_names(&mut package, catalog).await?;
            if let Some(pin) = package.metadata["git_revision"].as_str() {
                if pin.len() != 40 || !pin.bytes().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase()) {
                    return Err("expected full Git commit pin".into());
                }
                let PackageSource::Formula(ref mut archive) = package.source else { return Err("expected Git formula".into()); };
                archive.sha256 = pin.to_owned();
            }
            for dep in package.formula.runtime_dependencies() {
                if let Some(full) = qualified(&dep) {
                    if !self.jobs.contains_key(&dep) {
                        let mut next = self
                            .spares
                            .pop()
                            .ok_or("tap dependency worker limit exceeded")?;
                        next.name = full.rsplit('/').next().unwrap().to_owned();
                        self.jobs.insert(dep.clone(), next);
                        pending.push(dep);
                    }
                }
            }
            catalog.dynamic.insert(store, package);
            self.resolving = None;
        }
        Ok(())
    }
    pub(crate) async fn prepare(&mut self, package: &Package, stage: &Path, node: impl Fn(&[String]) -> Result<super::build_dependencies::Closure>) -> Result<FormulaReview> {
        let job = self
            .jobs
            .get_mut(&package.formula.name)
            .ok_or("missing formula job")?;
        if self.selected_hooks.contains(&package.formula.name) {
            job.approved_hook = Some(package.metadata["post_install"].as_str().ok_or("unreviewed post_install selection")?.to_owned());
        }
        let archive = package.archive()?;
        let path = job.root.path();
        let mut download = tempfile::tempfile_in(path)?;
        let url = reqwest::Url::parse(&archive.url)?;
        if crate::preparation_sandbox::active() || self.review_inputs {
            job.gate = Some(Gate::new(stage.parent().ok_or("missing workspace")?, &package.formula.name, &archive.sha256,
                self.download_review_index.clone(), self.known.remove(&package.formula.name).unwrap_or_default()));
        }
        let gate = job.gate.as_ref();
        let mut downloads = if let Some(pin) = package.metadata["git_revision"].as_str() {
            let (file, review) = super::git::snapshot(&archive.url, pin, path, None, gate).await?;
            download = file;
            vec![review]
        } else {
            let (response, urls) = reviewed_response(url, &archive.sha256, gate).await?;
            let request = |limit| {
                if !(self.review_downloads || crate::preparation_sandbox::active()) {
                    return Err(format!("download-size approval required for {}: {} bytes, SHA-256 {}", package.formula.name, limit, archive.sha256).into());
                }
                let output = stage.parent().ok_or("missing preparation workspace")?;
                let offer = json!({"package": package.formula.name, "sha256": archive.sha256, "limit": limit});
                super::review::confirm(output, &self.download_review_index, &offer)
            };
            let allowed = self.reviewed_sizes.get(&(package.formula.name.clone(), archive.sha256.clone()))
                .copied().unwrap_or(MAX_DOWNLOAD_BYTES);
            stream_verified(response, &archive.sha256, &mut download, allowed, request).await?;
            vec![DownloadReview { urls, sha256: archive.sha256.clone() }]
        };
        if package.metadata["xcode_build"] == true {
            let mirrors = if package.metadata["git_revision"].is_string() || archive.url.ends_with(".tar.gz") {
                super::git::swift_mirrors(&mut download, path, &mut downloads, gate).await?
            } else { Vec::new() };
            fs::write(path.join("git-inputs/xcode.json"), serde_json::to_vec(&mirrors)?)?;
        }
        if let Some(review) = super::npm::check_source(&downloads[0], &mut download, gate).await? {
            downloads.push(review);
        }
        if let Some(resources) = package.metadata["python_resources"].as_array() {
            for (index, resource) in resources.iter().enumerate() {
                let mut file =
                    File::create_new(path.join("python-inputs").join(index.to_string()))?;
                downloads.push(
                    download_verified(
                        reqwest::Url::parse(resource["url"].as_str().unwrap())?,
                        resource["sha256"].as_str().unwrap(),
                        &mut file,
                        2 << 30, gate,
                    )
                    .await?,
                );
            }
        }
        job.install_archive(download, stage, package, &mut downloads, node)?;
        Ok(FormulaReview {
            git_revision: package.metadata["git_revision"].as_str().map(str::to_owned),
            ran_post_install: job.approved_hook.is_some(),
            uses_keg_alias: job.uses_keg_alias,
            source_url: job.source_url.clone(),
            source: job.source.clone(),
            downloads,
        })
    }
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct FormulaReview {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub git_revision: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub ran_post_install: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub uses_keg_alias: bool,
    pub source_url: String,
    pub source: String,
    pub downloads: Vec<DownloadReview>,
}

impl FormulaReview {
    pub(crate) fn record_tool(&mut self, url: &str, sha256: &str) -> Result<()> {
        if self.downloads.len() >= 8192 { return Err("build dependency review exceeds limit".into()); }
        self.downloads.push(DownloadReview {urls: vec![url.to_owned()], sha256: sha256.to_owned()});
        Ok(())
    }
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct DownloadReview {
    pub(super) urls: Vec<String>,
    pub(crate) sha256: String,
}

fn validate_url(url: &reqwest::Url) -> Result<()> {
    if url.scheme() != "https"
        || url.domain().is_none()
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || url.as_str().len() > 8192
    {
        return Err("expected a credential-free HTTPS artifact URL on port 443".into());
    }
    Ok(())
}

// CDN query parameters may be bearer credentials. Keep the host and exact path for review.
pub(super) fn review_url(url: &reqwest::Url) -> String {
    let mut shown = url.clone();
    if shown.query().is_some() {
        shown.set_query(Some("REDACTED"));
    }
    shown.into()
}

pub(super) async fn reviewed_response(url: reqwest::Url, pin: &str, gate: Option<&Gate>) -> Result<(reqwest::Response, Vec<String>)> {
    artifact_response_using(url, reqwest::Method::GET, pin, gate).await
}

pub(crate) async fn probe(url: reqwest::Url) -> Option<(Vec<String>, Option<u64>)> {
    let (response, urls) = artifact_response_using(url, reqwest::Method::HEAD, "", None).await.ok()?;
    let bytes = response.headers().get(reqwest::header::CONTENT_LENGTH).and_then(|v| v.to_str().ok()?.parse().ok());
    Some((urls, bytes))
}

async fn artifact_response_using(mut url: reqwest::Url, method: reqwest::Method, pin: &str, gate: Option<&Gate>) -> Result<(reqwest::Response, Vec<String>)> {
    let mut urls = Vec::new();
    let origin = review_url(&url);
    let mut previous = None;
    let response = loop {
        validate_url(&url)?;
        if let Some(gate) = gate && previous.as_ref() != Some(&url.origin()) {
            let mut item = Input::new(&url, pin);
            if previous.is_some() { item.origin = Some(origin.clone()); }
            gate.approve(vec![item])?;
        }
        previous = Some(url.origin());
        let response = artifact_request_using(&url, method.clone()).await?;
        urls.push(review_url(&url));
        if !matches!(response.status().as_u16(), 301 | 302 | 303 | 307 | 308) {
            break response;
        }
        if urls.len() >= 6 {
            return Err("artifact exceeded five redirects".into());
        }
        url = url.join(
            response
                .headers()
                .get(reqwest::header::LOCATION)
                .ok_or("missing artifact redirect location")?
                .to_str()?,
        )?;
    };
    if !response.status().is_success() {
        return Err(format!("artifact download returned {}", response.status()).into());
    }
    Ok((response, urls))
}

pub(crate) async fn download_executable(url: &str, sha: &str, path: &Path) -> Result<()> {
    let mut file = File::create_new(path)?;
    download_verified(url.parse()?, sha, &mut file, MAX_DOWNLOAD_BYTES, None).await?;
    file.set_permissions(std::fs::Permissions::from_mode(0o755))?;
    Ok(())
}

async fn download_verified(
    url: reqwest::Url,
    sha: &str,
    download: &mut File,
    limit: u64, gate: Option<&Gate>,
) -> Result<DownloadReview> {
    let (response, urls) = reviewed_response(url, sha, gate).await?;
    write_verified_download(response, sha, download, limit).await?;
    Ok(DownloadReview { urls, sha256: sha.into() })
}

async fn write_verified_download(response: reqwest::Response, sha: &str, download: &mut File, limit: u64) -> Result<()> {
    stream_verified(response, sha, download, limit, |bytes| {
        Err(format!("tap download of {bytes} bytes exceeds the {limit}-byte limit").into())
    }).await
}

async fn stream_verified(mut response: reqwest::Response, sha: &str, download: &mut File,
                         mut limit: u64, mut approve: impl FnMut(u64) -> Result<()>) -> Result<()> {
    if let Some(length) = response.content_length().filter(|&length| length > limit) {
        approve(length)?;
        limit = length;
    }
    let mut bytes = 0u64;
    let mut digest = Sha256::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(reqwest::Error::without_url)?
    {
        bytes = bytes.checked_add(chunk.len() as u64).ok_or("download byte count overflow")?;
        if bytes > limit {
            let ceiling = bytes.max(limit.saturating_mul(2));
            approve(ceiling)?;
            limit = ceiling;
        }
        digest.update(&chunk);
        download.write_all(&chunk)?;
    }
    if super::hex(&digest.finalize()) != sha {
        return Err("vendor archive checksum mismatch".into());
    }
    Ok(())
}

// A tap may read relative inputs during resolution or installation. Materialize
// only regular files under a new root, before handing any source to Ruby.
async fn fetch_tap_tree(repo: &str, rev: &str, tree: &Path) -> Result<()> {
    let url = reqwest::Url::parse(&format!("https://codeload.github.com/{repo}/tar.gz/{rev}"))?;
    let mut response = artifact_request(&url).await?.error_for_status()?;
    let mut compressed = tempfile::tempfile_in(tree.parent().unwrap())?;
    let mut bytes = 0;
    while let Some(chunk) = response.chunk().await? {
        bytes += chunk.len();
        if bytes > 2 << 30 {
            return Err("tap snapshot exceeds download limit".into());
        }
        compressed.write_all(&chunk)?;
    }
    compressed.rewind()?;
    fs::create_dir(tree)?;
    let reader = flate2::read::GzDecoder::new(compressed).take(16 << 30);
    let mut archive = tar::Archive::new(reader);
    let mut prefix = None;
    let revision_suffix = format!("-{rev}");
    for (index, entry) in archive.entries()?.enumerate() {
        if index >= MAX_ARCHIVE_MEMBERS {
            return Err("too many tap snapshot entries".into());
        }
        let mut entry = entry?;
        if !entry.header().entry_type().is_file() {
            continue;
        }
        let path = entry.path()?;
        let suffix = tap_snapshot_path(&path, &revision_suffix, &mut prefix)?;
        if suffix.as_os_str().is_empty() {
            return Err("expected a file beneath the tap snapshot root".into());
        }
        let target = tree.join(suffix);
        fs::create_dir_all(target.parent().ok_or("missing snapshot parent")?)?;
        let mut file = File::create_new(target)?;
        let size = entry.size();
        if size > 2 << 30 || std::io::copy(&mut entry, &mut file)? != size {
            return Err("invalid tap snapshot file".into());
        }
    }
    let mut remaining = archive.into_inner();
    std::io::copy(&mut remaining, &mut std::io::sink())?;
    if remaining.limit() == 0 {
        return Err("tap snapshot exceeds expanded limit".into());
    }
    Ok(())
}

// GitHub names the archive wrapper after the current repository, even when the
// pinned codeload URL uses its former name. Every extracted file must share that wrapper.
fn tap_snapshot_path<'a>(path: &'a Path, revision_suffix: &str, prefix: &mut Option<String>) -> Result<&'a Path> {
    use std::path::Component;
    let mut parts = path.components();
    let Some(Component::Normal(first)) = parts.next() else {
        return Err("invalid tap snapshot root".into());
    };
    let root = first.to_str().ok_or("invalid tap snapshot root")?;
    match prefix {
        Some(expected) if expected != root => return Err("mixed tap snapshot roots".into()),
        None => {
            let repo = root.strip_suffix(revision_suffix).ok_or("tap snapshot root does not match pinned commit")?;
            if repo.is_empty() || matches!(repo, "." | "..")
                || !repo.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)) {
                return Err("invalid tap snapshot repository name".into());
            }
            *prefix = Some(root.to_owned());
        }
        _ => {}
    }
    let suffix = parts.as_path();
    if parts.any(|part| !matches!(part, Component::Normal(_))) {
        return Err("invalid tap snapshot path".into());
    }
    Ok(suffix)
}

async fn formula_inputs(
    catalog: &crate::catalog::Catalog,
    repo: &str,
    rev: &str,
    name: &str,
    root: &Path,
) -> Result<(String, String)> {
    let snapshot = format!("https://raw.githubusercontent.com/{repo}/{rev}");
    let (path, source) = pinned_formula_source(catalog, &snapshot, name).await?;
    let tree = root.join("tap-tree");
    fetch_tap_tree(repo, rev, &tree).await?;
    if fs::read(tree.join(&path))? != source.as_bytes() {
        return Err("tap snapshot differs from the pinned formula".into());
    }
    Ok((path, source))
}

// Update discovery evaluates metadata only. It never stages a vendor archive.
pub async fn update_metadata(
    catalog: &crate::catalog::Catalog,
    store: &str,
    repo: &str,
    rev: &str,
) -> Result<(String, Value)> {
    crate::integrated::require_normal_user()?;
    let workspace = tempfile::tempdir()?;
    let root = workspace.path().canonicalize()?;
    let name = qualified(store).ok_or("invalid tap identity")?;
    let (path, source) =
        formula_inputs(catalog, repo, rev, name.rsplit('/').next().unwrap(), &root).await?;
    let runtime = Runtime::open_in(&root)?;
    let evaluator = Interpreter::start(&runtime, &root, store, "resolve")?;
    let package = resolve_package(evaluator, store, rev, &path, &source)?;
    Ok((package.formula.effective_version(), package.metadata))
}

fn formula_paths(name: &str) -> Vec<String> {
    let mut paths = vec![format!("Formula/{name}.rb"), format!("{name}.rb")];
    if name.starts_with("lib") {
        paths.push(format!("Formula/lib/{name}.rb"));
    }
    if let Some(initial) = name.chars().next() {
        paths.push(format!("Formula/{initial}/{name}.rb"));
    }
    paths
}

async fn pinned_formula_source(
    catalog: &crate::catalog::Catalog,
    snapshot: &str,
    name: &str,
) -> Result<(String, String)> {
    let mut paths = formula_paths(name);
    let initial = name.chars().next().ok_or("empty formula name")?;
    paths.extend([format!("Casks/{name}.rb"), format!("Casks/{initial}/{name}.rb")]);
    for path in paths {
        if let Some(source) = catalog
            .text(&format!("{snapshot}/{path}"), 256 * 1024)
            .await?
        {
            return Ok((path, source));
        }
    }
    Err(format!("No available formula named {name} at the pinned tap revision.").into())
}

// Pin DNS for each hop. Only the GHCR blob retry can carry a pull token.
pub(super) async fn artifact_client(url: &reqwest::Url) -> Result<reqwest::Client> {
    let domain = url.domain().ok_or("invalid artifact host")?;
    let addrs: Vec<_> = tokio::net::lookup_host((domain, 443))
        .await?
        .filter(|a| match a.ip() {
            std::net::IpAddr::V4(ip) => {
                let a = ip.octets();
                !ip.is_private()
                    && !ip.is_loopback()
                    && !ip.is_link_local()
                    && !ip.is_documentation()
                    && a[0] != 0
                    && a[0] < 224
                    && !(a[0] == 100 && (64..128).contains(&a[1]))
                    && !(a[0] == 198 && (18..20).contains(&a[1]))
                    && !(a[0] == 192 && (a[1] == 0 || (a[1] == 88 && a[2] == 99)))
            }
            _ => false,
        })
        .collect();
    if addrs.is_empty() {
        return Err("no public IPv4 artifact address".into());
    }
    let client = reqwest::Client::builder()
        .user_agent("IrnBru")
        .https_only(true)
        .no_proxy()
        .resolve_to_addrs(domain, &addrs)
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(30))
        .read_timeout(Duration::from_secs(60))
        .timeout(Duration::from_secs(6 * 3600))
        .build()?;
    Ok(client)
}

pub(super) async fn artifact_request(url: &reqwest::Url) -> Result<reqwest::Response> {
    artifact_request_using(url, reqwest::Method::GET).await
}

async fn artifact_request_using(url: &reqwest::Url, method: reqwest::Method) -> Result<reqwest::Response> {
    let client = artifact_client(url).await?;
    let response = client
        .request(method.clone(), url.clone())
        .send()
        .await
        .map_err(reqwest::Error::without_url)?;
    Ok(zb_io::network::download::ghcr_blob_response(&client, url, method, response).await?)
}

fn resolve_package(
    evaluator: Interpreter,
    store: &str,
    rev: &str,
    path: &str,
    source: &str,
) -> Result<Package> {
    let mut model: Value =
        serde_json::from_slice(&evaluator.evaluate(store, source, path, || Ok(()))?)?;
    let version = model["version"]
        .as_str()
        .ok_or("missing version")?
        .to_owned();
    component(&version)?;
    let url = model["url"].as_str().ok_or("missing URL")?.to_owned();
    let parsed = reqwest::Url::parse(&url)?;
    validate_url(&parsed)?;
    let sha = model["sha256"]
        .as_str()
        .ok_or("missing archive checksum")?
        .to_owned();
    if model.get("git_revision").is_some() {
        if !sha.is_empty() || path.starts_with("Casks/") || model.get("bottle_tag").is_some() || !model["git_revision"].is_string() {
            return Err("expected a pinned Git formula source".into());
        }
    } else if sha.len() != 64 || !sha.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err("tap artifact requires a valid SHA-256 checksum".into());
    }
    if version.len() > 100 {
        return Err("formula version exceeds 100 bytes".into());
    }
    model.as_object_mut().ok_or("invalid tap metadata")?.remove("tap_cask_binaries");
    if path.starts_with("Casks/") {
        let mut data = model.as_object_mut().unwrap().remove("cask").ok_or("missing cask metadata")?;
        for key in ["version", "url", "sha256"] { data[key] = model[key].clone(); }
        let pkg = crate::catalog::cask::binary_package(store, data, crate::catalog::cask::host_platform()?, false)?;
        let PackageSource::Cask(binary) = pkg.source else { unreachable!() };
        model["tap_cask_binaries"] = json!(binary.binaries);
        model["cask_notices"] = json!(binary.notices);
    }
    let conflicts: Vec<String> = serde_json::from_value(model["conflicts"].clone())?;
    if conflicts.len() > 32
        || conflicts
            .iter()
            .any(|name| store_name(&format!("owner/tap/{name}")).is_none())
    {
        return Err("unsupported formula conflict".into());
    }
    let dependencies: Vec<String> = serde_json::from_value(
        model
            .as_object_mut()
            .ok_or("invalid formula metadata")?
            .remove("dependencies")
            .ok_or("missing dependencies")?,
    )?;
    if let Some(resources) = model.get("python_resources") {
        let resources = resources.as_array().ok_or("invalid Python resources")?;
        if resources.len() > 4096 {
            return Err("unsupported Python source distribution".into());
        }
        for resource in resources {
            let url = reqwest::Url::parse(resource["url"].as_str().ok_or("missing resource URL")?)?;
            let sha = resource["sha256"]
                .as_str()
                .ok_or("missing resource digest")?;
            validate_url(&url)?;
            if sha.len() != 64 || !sha.bytes().all(|b| b.is_ascii_hexdigit()) {
                return Err("unsupported Python resource".into());
            }
        }
    }
    let dependencies = dependencies
        .into_iter()
        .map(|dep| {
            if dep.contains('/') {
                store_name(&dep).ok_or("invalid qualified tap dependency".into())
            } else {
                Ok(dep)
            }
        })
        .collect::<Result<Vec<_>>>()?;
    for dep in &dependencies {
        if qualified(dep).is_some() {
            continue;
        }
        crate::policy::core_name(dep)?;
        if dep.len() > 128
            || ["tap.", "formula.", "npm.", "rustup."]
                .iter()
                .any(|prefix| dep.starts_with(prefix))
        {
            return Err("expected a bare core dependency".into());
        }
    }
    if !dependencies.is_empty() {
        model["dependencies"] = json!(dependencies);
    }
    if let Some(hook) = model.get("post_install") {
        let body = hook.as_str().ok_or("invalid post_install source")?;
        if body.is_empty() || body.len() > 32768 || !source.contains(body) { return Err("post_install differs from pinned source".into()); }
    }
    model["revision"] = rev.into();
    model["formula_sha256"] = hash(source.as_bytes()).into();
    let formula = serde_json::from_value(
        json!({"name":store,"versions":{"stable":version},"dependencies":dependencies,"bottle":{"stable":{"files":{}}}}),
    )?;
    Ok(Package {
        formula,
        metadata: model,
        reviewed_core_pin: false,
        source: PackageSource::Formula(zb_core::SelectedBottle {
            url,
            sha256: sha,
            tag: format!("commit-{rev}"),
            cellar: None,
        }),
    })
}

impl Job {
    fn package(&mut self, store: &str, rev: &str) -> Result<Package> {
        resolve_package(
            self.resolve.take().unwrap(),
            store,
            rev,
            &self.source_path,
            &self.source,
        )
    }
    fn install_archive(
        &mut self,
        mut download: File,
        stage: &Path,
        package: &Package,
        downloads: &mut Vec<DownloadReview>,
        node: impl Fn(&[String]) -> Result<super::build_dependencies::Closure>,
    ) -> Result<()> {
        let path = self.root.path();
        download.rewind()?;
        let mut magic = [0; 4];
        download.read_exact(&mut magic)?;
        let is_tar = magic.starts_with(&[0x1f, 0x8b]);
        let url = reqwest::Url::parse(&package.archive()?.url)?;
        let filename = url.path_segments().and_then(|mut p| p.next_back()).ok_or("missing artifact filename")?;
        let opaque = [".jar", ".apk", ".rock", ".docx", ".xlsx", ".pptx", ".ttf", ".otf", ".pkg", ".mpkg"]
            .iter().any(|extension| filename.ends_with(extension));
        let raw = package.metadata["git_revision"].is_null() && (opaque || magic.starts_with(b"#!") || package.metadata["uncompressed"].as_bool() == Some(true)
            || zb_io::extraction::patch::macos::is_standalone_executable(&mut download, &magic)?);
        download.rewind()?;
        if package.metadata["bottle_tag"].is_string() {
            if !is_tar {
                return Err("expected a gzip bottle".into());
            }
            let keg = path.join("keg");
            fs::create_dir(&keg)?;
            let store = &package.formula.name;
            let version = package.formula.effective_version();
            let root = format!("{}/{version}", self.name);
            unpack_tar(download, &keg, Some(&root))?;
            // Tap racks are qualified in our store. Core dependency racks keep their short names.
            let mut mappings = Vec::new();
            let installed = format!("/opt/bru/pkg/{store}/{version}");
            // Same immutable alias as BottlePlan.relocationAlias. Try the full path
            // first, then this shorter spelling for fixed-width binary strings.
            let token = URL_SAFE_NO_PAD.encode(&Sha256::digest(installed.as_bytes())[..8]);
            let alias = format!("/opt/bru/pkg/.{token}");
            for prefix in ["/opt/homebrew/Cellar", "@@HOMEBREW_CELLAR@@", "/opt/bru/pkg"] {
                let original = format!("{prefix}/{root}");
                // The qualified rack may not fit a compiled-in path. Formula-owned data
                // under share/<name> is also published at this shorter, reviewed path.
                let data = format!("share/{}", self.name);
                if installed.len() > original.len() && keg.join(&data).symlink_metadata().is_ok_and(|m| m.is_dir()) {
                    mappings.push((format!("{original}/{data}"), format!("/opt/bru/{data}")));
                }
                mappings.push((original.clone(), installed.clone()));
                if installed.len() > original.len() && alias.len() <= original.len() {
                    mappings.push((original, alias.clone()));
                }
            }
            // Homebrew's opt paths use unqualified names even for tapped dependencies.
            let mut opt_names = BTreeMap::from([(self.name.clone(), store.clone())]);
            for dep in &package.formula.dependencies {
                let short = qualified(dep).map(|name| name.rsplit('/').next().unwrap().to_owned())
                    .unwrap_or_else(|| dep.clone());
                if opt_names.insert(short, dep.clone()).is_some_and(|other| other != *dep) {
                    return Err("ambiguous bottle dependency opt path".into());
                }
            }
            for (short, owner) in opt_names {
                if short == owner { continue; }
                for prefix in ["/opt/homebrew/opt", "@@HOMEBREW_PREFIX@@/opt", "/opt/bru/opt"] {
                    mappings.push((format!("{prefix}/{short}"), format!("/opt/bru/opt/{owner}")));
                }
            }
            zb_io::extraction::patch::macos::relocate_prepared_keg(
                &keg, store, &version, "/opt/homebrew", mappings.clone()
            )?;
            self.uses_keg_alias = crate::preparation::check_relocated_paths(
                &keg, &mappings, "/opt/homebrew", Some(&alias)
            )?;
            if let Some(body) = &self.approved_hook {
                fs::create_dir(path.join("archive"))?;
                self.install.take().ok_or("formula job already consumed")?.run(
                    json!({"store":store,"source":self.source,"path":self.source_path,"post_install":body,"poured":true}),
                    || Ok(()),
                )?;
            }
            fs::rename(keg, stage)?;
            return Ok(());
        }
        let unpack = path.join("archive");
        fs::create_dir(&unpack)?;
        if let Some(binaries) = package.metadata.get("tap_cask_binaries") {
            if !is_tar { return Err("expected gzip tar for binary cask".into()); }
            unpack_tar(download, &unpack, None)?;
            let binaries: BTreeMap<String, String> = serde_json::from_value(binaries.clone())?;
            fs::create_dir(stage)?;
            let payload = stage.join("libexec");
            fs::rename(&unpack, &payload)?;
            let payload = payload.canonicalize()?;
            fs::create_dir(stage.join("bin"))?;
            for (target, source) in binaries {
                let file = payload.join(&source);
                if file.canonicalize()? != file || !file.is_file() || file.metadata()?.mode() & 0o111 == 0 {
                    return Err("invalid cask binary source".into());
                }
                std::os::unix::fs::symlink(Path::new("../libexec").join(source), stage.join("bin").join(target))?;
            }
            return Ok(());
        }
        let python = package.metadata["python_resources"].as_array();
        if package.metadata["git_revision"].is_string() {
            extract_tar(download, &unpack, None, true)?;
            strip_archive_wrapper(&unpack)?;
        } else if python.is_some() {
            unpack_sdist(download, &unpack)?;
        } else if raw {
            let url = reqwest::Url::parse(&package.archive()?.url)?;
            let name = url
                .path_segments()
                .and_then(|mut s| s.next_back())
                .ok_or("missing artifact filename")?;
            component(name)?;
            std::io::copy(&mut download, &mut File::create_new(unpack.join(name))?)?;
        } else if is_tar && [".tar.gz", ".tgz", ".crate"].iter().any(|s| filename.ends_with(s)) {
            extract_tar(download, &unpack, None, true)?;
            strip_archive_wrapper(&unpack)?;
        } else if magic == *b"PK\x03\x04" {
            unpack_zip(download, &unpack)?;
        } else {
            super::archive::extract(download, &unpack, &package.archive()?.url, true)?;
            strip_archive_wrapper(&unpack)?;
        }
        let keg = path.join("keg");
        fs::create_dir(&keg)?;
        // Snapshot archive bytes before Ruby sees a writable buildpath. Executables
        // may be renamed by bin.install. Identify them by content, never by a caller path.
        let vendor = path.join("vendor");
        let mut members = super::invocation::Members::new();
        for entry in walkdir::WalkDir::new(&unpack).min_depth(1) {
            let entry = entry?;
            let relative = entry.path().strip_prefix(&unpack)?;
            let dest = vendor.join(relative);
            if entry.file_type().is_dir() {
                fs::create_dir(&dest)?;
            } else if entry.file_type().is_file() {
                fs::copy(entry.path(), &dest)?;
                let executable = entry.metadata()?.mode() & 0o111 != 0 || (raw && !opaque)
                    || completion::is_native_executable(&dest)?;
                fs::set_permissions(
                    &dest,
                    fs::Permissions::from_mode(if executable { 0o555 } else { 0o444 }),
                )?;
                if executable {
                    members.insert(
                        super::hex(&completion::binary_digest(&dest)?),
                        relative.to_owned(),
                    );
                }
            } else if !entry.file_type().is_symlink() {
                return Err("unsupported archive snapshot member".into());
            }
        }
        let primary = vendor.join(&self.name);
        let digest = if primary.is_file() {
            Some(completion::binary_digest(&primary)?)
        } else {
            None
        };
        let mut built_python = None;
        let mut build_roots = super::build_dependencies::roots(package)?;
        let mut build_kegs = BTreeMap::new();
        let mut prepared_go_module = false;
        let has_build_tools = !build_roots.is_empty() || package.metadata["xcode_build"] == true;
        if has_build_tools { build_roots.extend(package.formula.dependencies.iter().cloned()); }
        let mut build_count = 0u64;
        let resolve_tools = node;
        let mut node = Some(&resolve_tools);
        self.install
            .take()
            .ok_or("formula job already consumed")?
            .run(
                json!({"store":package.formula.name,"source":self.source,"path":self.source_path,"post_install":self.approved_hook,"build_aliases":package.metadata["build_aliases"]}),
                || {
                    let signal = format!("build-{build_count}");
                    if fs::symlink_metadata(path.join("requests").join(&signal)).is_ok() {
                        use std::os::unix::fs::OpenOptionsExt;
                        if build_count >= 128 { return Err("unexpected formula build request".into()); }
                        let file = fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                            .open(path.join("requests").join(format!("{signal}.json")))?;
                        if !file.metadata()?.is_file() || file.metadata()?.len() > 8192 { return Err("invalid build request".into()); }
                        let request: super::build::Request = serde_json::from_reader(file.take(8193))?;
                        if !has_build_tools {
                            let tool = Path::new(request.argv.first().ok_or("empty build command")?);
                            if let Some(dep) = package.formula.dependencies.iter().find(|dep|
                                tool.parent() == Some(Path::new("/opt/bru/opt").join(dep).join("bin").as_path())) {
                                if build_count == 0 { build_roots.push(dep.clone()); }
                                if !build_roots.contains(dep) { return Err("unavailable runtime build tool".into()); }
                            } else if build_count == 0 || !tool.starts_with(&keg) {
                                return Err("expected a declared dependency or staged executable".into());
                            }
                        }
                        let builder = self.builder.as_mut().ok_or("missing build worker")?;
                        let pipe = builder.child.stdin.as_mut().unwrap();
                        if build_count == 0 {
                            let closure = resolve_tools(&build_roots)?;
                            writeln!(pipe,"{}",serde_json::to_string(&closure)?)?;
                            build_kegs = closure.0;
                        }
                        if build_kegs.contains_key("go") && !prepared_go_module {
                            if request.cwd != "." && !crate::preparation::safe_path(&request.cwd) {
                                return Err("invalid source build directory".into());
                            }
                            // Use the immutable archive snapshot, even if Ruby rewrote its worktree.
                            let cwd = vendor.join(&request.cwd);
                            if let Some(module) = super::gomod::module_root(&vendor, &cwd) {
                                super::gomod::prefetch(module, path, downloads, self.gate.as_ref())?;
                                prepared_go_module = true;
                            }
                        }
                        writeln!(pipe,"{}",serde_json::to_string(&request)?)?;
                        let started = Instant::now();
                        while builder.stdout.metadata()?.len() <= build_count {
                            crate::cancel::check()?;
                            if let Some(status) = builder.child.try_wait()? {
                                let length = builder.stderr.metadata()?.len();
                                builder.stderr.seek(std::io::SeekFrom::Start(length.saturating_sub(4096)))?;
                                let mut log = Vec::new();
                                Read::by_ref(&mut builder.stderr).take(4096).read_to_end(&mut log)?;
                                return Err(format!("source build failed ({status}): {}",String::from_utf8_lossy(&log)).into());
                            }
                            if started.elapsed() > builder.timeout { return Err("source build timed out".into()); }
                            std::thread::sleep(Duration::from_millis(20));
                        }
                        File::create_new(path.join("answers").join(signal))?;
                        build_count += 1;
                    }
                    if fs::symlink_metadata(path.join("requests/npm")).is_ok() && let Some(resolve_node) = node.take() {
                        if !package.formula.runtime_dependencies().iter().any(|d| d == "node") {
                            return Err("npm install requires a declared core node dependency".into());
                        }
                        if let Some(gate) = &self.gate { super::npm::review_lock(&vendor, gate)?; }
                        let mut registry = super::npm::Registry::new();
                        self.npm.take().ok_or("npm builder already consumed")?
                            .run(serde_json::to_value(resolve_node(&["node".into()])?)?, || registry.poll(path, downloads, self.gate.as_ref()))?;
                        // Ruby moves its own result. The broker never writes through a Ruby-controlled directory.
                        fs::rename(path.join("npm-work/prefix"), path.join("npm-result"))?;
                        File::create_new(path.join("answers/npm"))?;
                    }
                    if built_python.is_none() && fs::symlink_metadata(path.join("requests/python")).is_ok() {
                        use std::os::unix::fs::OpenOptionsExt;
                        let input = fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                            .open(path.join("requests/python-options"))?;
                        if !input.metadata()?.is_file() || input.metadata()?.len() > 4096 { return Err("invalid virtualenv options".into()); }
                        let options: Value = serde_json::from_reader(input.take(4097))?;
                        let dep = options["dependency"].as_str().ok_or("missing virtualenv interpreter")?;
                        if super::python::version(dep).is_none() || !package.formula.dependencies.iter().any(|d| d == dep) {
                            return Err("undeclared virtualenv interpreter".into());
                        }
                        let count = python.map_or(0, Vec::len);
                        let closure = resolve_tools(&[dep.to_owned()])?;
                        self.python
                            .take()
                            .ok_or("Python builder already consumed")?
                            .run(json!({"count":count,"store":package.formula.name,"dependency":dep,"closure":closure}), || {
                                Ok(())
                            })?;
                        File::create_new(path.join("answers/python"))?;
                        built_python = Some(dep.to_owned());
                    }
                    for shell in SHELLS {
                        // Request files are untrusted signals. Never open or follow them.
                        if !self.completions.contains_key(shell)
                            || fs::symlink_metadata(path.join("requests").join(shell)).is_err()
                        {
                            continue;
                        }
                        use std::os::unix::fs::OpenOptionsExt;
                        let file = fs::OpenOptions::new()
                            .read(true)
                            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                            .open(path.join("requests").join(format!("{shell}.json")))?;
                        if !file.metadata()?.is_file() || file.metadata()?.len() > 8192 {
                            return Err("invalid invocation request".into());
                        }
                        let call: super::invocation::Invocation =
                            serde_json::from_reader(file.take(8193))?;
                        if build_count > 0 && !members.contains_key(&call.digest) {
                            let size = call.size.ok_or("missing completion executable size")?;
                            let snapshot = super::invocation::snapshot_built(path, &call.digest, size)?;
                            members.insert(call.digest.clone(), snapshot);
                        }
                        let member = members
                            .get(&call.digest)
                            .ok_or("invocation requires a verified archive executable")?
                            .clone();
                        let release = super::invocation::Release {
                            invocation: call,
                            member,
                        };
                        let mut runner = self.completions.remove(shell).unwrap();
                        let output = runner.run(shell, &serde_json::to_vec(&release)?)?;
                        let mut answer = tempfile::NamedTempFile::new_in(path)?;
                        std::io::copy(output, answer.as_file_mut())?;
                        answer.persist_noclobber(path.join("answers").join(shell))?;
                    }
                    Ok(())
                },
            )?;
        if !fs::symlink_metadata(&keg)?.is_dir() {
            return Err("invalid formula output root".into());
        }
        let keg_path = keg.to_str().ok_or("invalid staging path")?;
        let opt_path = format!("/opt/bru/opt/{}", package.formula.name);
        // Rewrite embedded paths in generated configuration before the broader
        // keg substitution, including copies installed under share.
        let mut paths = vec![
            (format!("{keg_path}/etc"), "/etc".to_owned()),
            (format!("{keg_path}/var"), "/var".to_owned()),
            (keg_path.to_owned(), opt_path.clone()),
        ];
        if build_count > 0 {
            paths.push((path.join("build-work/prefix").to_str().ok_or("invalid build path")?.into(), opt_path.clone()));
            for (dep, selected) in &build_kegs {
                paths.push((selected.to_str().ok_or("invalid dependency path")?.into(), format!("/opt/bru/opt/{dep}")));
            }
        }
        let paths: Vec<_> = paths.iter().map(|(old, new)| (old.as_str(), new.as_str())).collect();
        for (index, e) in walkdir::WalkDir::new(&keg)
            .follow_root_links(false)
            .into_iter()
            .enumerate()
        {
            let e = e?;
            if index > MAX_ARCHIVE_MEMBERS || e.depth() > MAX_PATH_DEPTH {
                return Err("formula output exceeds the file-only profile".into());
            }
            if e.file_type().is_symlink() && e.path().parent() == Some(keg.join("libexec/bin").as_path()) {
                let mut interpreter = false;
                for dep in &package.formula.dependencies {
                    let Some(version) = super::python::version(dep) else { continue };
                    let python = format!("python{version}");
                    if !["python", "python3", &python].contains(&e.file_name().to_str().unwrap_or("")) { continue; }
                    let target = Path::new("/opt/bru/opt").join(dep).join("bin").join(&python);
                    if built_python.as_ref() == Some(dep) && fs::read_link(e.path())? == target {
                        interpreter = true;
                    } else if let Some(dir) = build_kegs.get(dep) {
                        let selected = dir.join("bin").join(&python).canonicalize()?;
                        // Normalize each private interpreter alias, including chains whose
                        // last link was already normalized earlier in this walk.
                        let link = fs::read_link(e.path())?;
                        let sibling = keg.join("libexec/bin").join(&python);
                        if link == target || (link == Path::new(&python) && fs::read_link(sibling).ok().as_ref() == Some(&target))
                            || e.path().canonicalize().ok().as_ref() == Some(&selected) {
                            fs::remove_file(e.path())?;
                            std::os::unix::fs::symlink(target, e.path())?;
                            interpreter = true;
                        }
                    }
                }
                if interpreter { continue; }
            }
            if e.file_type().is_symlink() {
                let link = fs::read_link(e.path())?;
                let resolved = e.path().canonicalize()?;
                if link.is_relative() && resolved.starts_with(&keg) && resolved.is_file() {
                    continue;
                }
                return Err("formula symlink must resolve to a file inside the keg".into());
            }
            if !e.file_type().is_dir() && !(e.file_type().is_file() && e.metadata()?.nlink() == 1) {
                return Err("unsupported formula output type".into());
            }
            let relative = e.path().strip_prefix(&keg)?;
            if e.file_type().is_file()
                && relative.parent() == Some(Path::new("bin"))
                && e.metadata()?.len() < 4096
            {
                let contents = fs::read(e.path())?;
                if let Some(target) = std::str::from_utf8(&contents)
                    .ok()
                    .and_then(|body| body.strip_prefix("#!/bin/bash\nexec \""))
                    .and_then(|body| body.strip_suffix("\" \"$@\"\n"))
                {
                    let target = Path::new(target);
                    if let Ok(relative) = target.strip_prefix(keg.join("libexec")) {
                        if target.canonicalize()? != target
                            || !target.is_file()
                            || target.metadata()?.mode() & 0o111 == 0
                            || !relative
                                .components()
                                .all(|p| matches!(p, std::path::Component::Normal(_)))
                        {
                            return Err("invalid formula launcher target".into());
                        }
                    }
                }
            }
            if e.file_type().is_file() {
                let size = e.metadata()?.len();
                if size > zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
                    return Err("oversized formula output".into());
                }
                zb_io::extraction::patch::rewrite_text_file(e.path(), &paths)?;
            }
            // Shells source completion files. Vendor archive modes sometimes mark them executable.
            if e.file_type().is_file()
                && [
                    "etc/bash_completion.d",
                    "share/zsh/site-functions",
                    "share/fish/vendor_completions.d",
                ]
                .iter()
                .any(|directory| relative.parent() == Some(Path::new(directory)))
            {
                fs::set_permissions(e.path(), fs::Permissions::from_mode(0o644))?;
            }
        }
        if let Some(digest) = digest {
            stage_vendor_aliases(&path.join("vendor"), &keg.join("bin"), &self.name, digest)?;
        }
        // Homebrew's completion writers may need these ancestors during install.
        for relative in [
            "etc/bash_completion.d",
            "share/fish/vendor_completions.d",
            "share/zsh/site-functions",
            "share/fish",
            "share/zsh",
            "etc",
            "share",
        ] {
            let directory = keg.join(relative);
            if directory.is_dir() && fs::read_dir(&directory)?.next().is_none() {
                fs::remove_dir(directory)?;
            }
        }
        if build_count > 0 {
            // Linking a staged core bottle can copy its unrelocated install name into
            // the new executable. Relocate validated output before recording its digest.
            let mappings = vec![(path.join("build-work/prefix").to_string_lossy().into_owned(), opt_path)];
            zb_io::extraction::patch::macos::relocate_prepared_keg(
                &keg, &package.formula.name, &package.formula.effective_version(),
                "/opt/homebrew", mappings.clone(),
            )?;
            crate::preparation::reject_build_paths(&keg, &mappings, "/opt/homebrew")?;
        }
        fs::rename(keg, stage)?;
        Ok(())
    }
}

// Translate aliases created beside the immutable executable to sibling links
// in the keg, after the regular-file tree has passed inspection.
fn stage_vendor_aliases(vendor: &Path, bin: &Path, name: &str, digest: [u8; 32]) -> Result<()> {
    let mut aliases = Vec::new();
    for entry in fs::read_dir(vendor)? {
        let entry = entry?;
        if !entry.file_type()?.is_symlink() {
            continue;
        }
        let alias = entry
            .file_name()
            .into_string()
            .map_err(|_| "invalid command alias")?;
        component(&alias)?;
        if aliases.len() >= 15 || !entry.file_type()?.is_symlink() {
            return Err("unexpected output beside verified executable".into());
        }
        let target = fs::read_link(entry.path())?;
        if target != Path::new(name) && target != vendor.join(name) {
            return Err("vendor alias must name the verified executable".into());
        }
        aliases.push(alias);
    }
    if !aliases.is_empty() {
        let primary = bin.join(name);
        if !fs::symlink_metadata(bin)?.is_dir()
            || !fs::symlink_metadata(&primary)?.is_file()
            || completion::binary_digest(&primary)? != digest
        {
            return Err("vendor alias requires matching installed executable".into());
        }
        for alias in aliases {
            std::os::unix::fs::symlink(name, bin.join(alias))?;
        }
    }
    Ok(())
}

fn unpack_sdist(file: File, dest: &Path) -> Result<()> {
    let mut archive = tar::Archive::new(flate2::read::GzDecoder::new(file));
    let mut total = 0u64;
    let mut root = None;
    for (index, entry) in archive.entries()?.enumerate() {
        let mut entry = entry?;
        let path = entry.path()?.into_owned();
        let mut components = path.components();
        let top = components.next().ok_or("empty sdist path")?;
        if root.is_none() {
            root = Some(top.as_os_str().to_owned());
        }
        if root.as_deref() != Some(top.as_os_str())
            || path
                .components()
                .any(|c| !matches!(c, std::path::Component::Normal(_)))
        {
            return Err("invalid sdist path".into());
        }
        let rel = components.as_path();
        total = total
            .checked_add(entry.size())
            .ok_or("invalid sdist size")?;
        if index >= MAX_ARCHIVE_MEMBERS || total > MAX_EXPANDED_BYTES {
            return Err("oversized sdist".into());
        }
        let out = dest.join(rel);
        if entry.header().entry_type().is_dir() {
            fs::create_dir_all(out)?;
        } else if entry.header().entry_type().is_file() && !rel.as_os_str().is_empty() {
            fs::create_dir_all(out.parent().unwrap())?;
            std::io::copy(&mut entry, &mut File::create_new(out)?)?;
        } else {
            return Err("unsupported sdist member".into());
        }
    }
    Ok(())
}

fn unpack_zip(download: File, unpack: &Path) -> Result<()> {
    let mut zip = zip::ZipArchive::new(download)?;
    if zip.len() > MAX_ARCHIVE_MEMBERS {
        return Err("too many vendor ZIP members".into());
    }
    let mut total = 0u64;
    for i in 0..zip.len() {
        let mut member = zip.by_index(i)?;
        let path = member.name()?.into_owned();
        let relative = path.strip_suffix('/').unwrap_or(&path);
        if relative.split('/').count() > MAX_PATH_DEPTH {
            return Err("ZIP path exceeds depth limit".into());
        }
        if relative
            .rsplit('/')
            .next()
            .is_some_and(|n| n.starts_with("._"))
        {
            if member.size() > 65536 {
                return Err("oversized AppleDouble metadata".into());
            }
            let mut data = Vec::new();
            member.by_ref().take(65537).read_to_end(&mut data)?;
            check_appledouble(&data)?;
            continue;
        }
        for part in relative.split('/') {
            component(&part.replace(' ', "_"))?;
        }
        let dest = unpack.join(relative);
        let mode = member.unix_mode().unwrap_or(0o100644);
        if path.ends_with('/') {
            if mode & 0o170000 != 0o040000 || member.size() != 0 {
                return Err("invalid ZIP directory".into());
            }
            fs::create_dir_all(&dest)?;
            continue;
        }
        if mode & 0o170000 != 0o100000 {
            return Err(format!("ZIP member {relative:?} is not a regular file (mode {mode:o})").into());
        }
        let limit = zb_io::extraction::MAX_BOTTLE_FILE_BYTES;
        if member.size() > limit {
            return Err(format!("ZIP member {relative:?} declares {} bytes, exceeding the {limit}-byte file limit", member.size()).into());
        }
        total += member.size();
        if total > MAX_EXPANDED_BYTES {
            return Err("expanded ZIP exceeds limit".into());
        }
        fs::create_dir_all(dest.parent().unwrap())?;
        let mut file = File::create_new(&dest)?;
        let size = member.size();
        if std::io::copy(&mut member.by_ref().take(size + 1), &mut file)? != size {
            return Err("invalid ZIP member size".into());
        }
        file.set_permissions(fs::Permissions::from_mode(if mode & 0o111 != 0 {
            0o755
        } else {
            0o644
        }))?;
    }
    strip_archive_wrapper(unpack)
}

fn strip_archive_wrapper(unpack: &Path) -> Result<()> {
    // Homebrew stages inside a single enclosing directory, otherwise at the root.
    let mut roots = fs::read_dir(unpack)?;
    if let Some(root) = roots.next().transpose()?
        && roots.next().transpose()?.is_none()
        && root.file_type()?.is_dir()
    {
        let staging = tempfile::tempdir_in(unpack.parent().unwrap())?;
        let wrapped = staging.path().join("wrapped");
        fs::rename(root.path(), &wrapped)?;
        for entry in fs::read_dir(wrapped)? {
            let entry = entry?;
            fs::rename(entry.path(), unpack.join(entry.file_name()))?;
        }
    }
    Ok(())
}

// Finder metadata is outside the file-only profile. A resource fork can contain
// package payload, so a sidecar carrying one must fail the pour.
fn check_appledouble(data: &[u8]) -> Result<()> {
    if data.len() < 26 || !data.starts_with(&[0, 5, 22, 7, 0, 2, 0, 0]) {
        return Err("invalid AppleDouble header".into());
    }
    let count = u16::from_be_bytes([data[24], data[25]]) as usize;
    let descriptors = data
        .get(26..26 + count * 12)
        .ok_or("invalid AppleDouble index")?;
    for entry in descriptors.chunks_exact(12) {
        let number = |bytes: &[u8]| u32::from_be_bytes(bytes.try_into().unwrap()) as usize;
        let kind = number(&entry[..4]);
        let offset = number(&entry[4..8]);
        let length = number(&entry[8..]);
        if offset < 26 + descriptors.len()
            || offset + length > data.len()
            || !(kind == 9 || (kind == 2 && length == 0))
        {
            return Err("unsupported AppleDouble payload".into());
        }
    }
    Ok(())
}

// Vendor tarballs are flat. Bottle paths must descend from the selected keg.
// Raw headers prevent hidden extension records from bypassing the entry and size limits.
// PAX values can contain arbitrary bytes. Consume the declared record length
// before inspecting the next key. None of these attributes are applied to disk.
fn check_pax_metadata(mut data: &[u8], global: bool) -> Result<()> {
    if data.is_empty() { return Err("empty PAX metadata".into()); }
    while !data.is_empty() {
        let space = data.iter().position(|&b| b == b' ').ok_or("missing PAX record length")?;
        let digits = &data[..space];
        if digits.is_empty() || !digits.iter().all(u8::is_ascii_digit) {
            return Err("invalid PAX record length".into());
        }
        let length: usize = std::str::from_utf8(digits)?.parse()?;
        let body = data.get(space + 1..length).and_then(|r| r.strip_suffix(b"\n"))
            .ok_or("invalid PAX record boundary")?;
        let eq = body.iter().position(|&b| b == b'=').ok_or("missing PAX record key")?;
        let key = std::str::from_utf8(&body[..eq])?;
        let value = &body[eq + 1..];
        let xattr = key.strip_prefix("LIBARCHIVE.xattr.").or_else(|| key.strip_prefix("SCHILY.xattr."));
        let inert = matches!(key, "mtime" | "atime" | "ctime")
            || (key == "SCHILY.fflags" && value == b"compressed")
            || xattr.is_some_and(|name| name == "com.apple.provenance" || name.starts_with("com.apple.cs."));
        if key != "comment" && (global || !inert) {
            return Err("unsupported PAX metadata".into());
        }
        data = &data[length..];
    }
    Ok(())
}

fn unpack_tar(download: File, unpack: &Path, bottle_root: Option<&str>) -> Result<()> {
    extract_tar(download, unpack, bottle_root, false)
}

fn extract_tar(download: File, unpack: &Path, bottle_root: Option<&str>, source_links: bool) -> Result<()> {
    extract_tar_stream(flate2::read::MultiGzDecoder::new(download), unpack, bottle_root, source_links)
}

pub(super) fn extract_tar_stream(reader: impl Read, unpack: &Path, bottle_root: Option<&str>, source_links: bool) -> Result<()> {
    let mut links = Vec::new();
    let mut long_name = None;
    let mut tar = tar::Archive::new(reader);
    let mut total = 0u64;
    for (index, member) in tar.entries()?.raw(true).enumerate() {
        if index >= MAX_ARCHIVE_MEMBERS {
            return Err("too many vendor tar members".into());
        }
        let mut member = member?;
        if member.header().entry_type().is_gnu_longname() {
            if long_name.is_some() || !(2..=1025).contains(&member.size()) {
                return Err("invalid GNU tar long name".into());
            }
            let mut data = Vec::new();
            member.read_to_end(&mut data)?;
            let name = std::ffi::CStr::from_bytes_with_nul(&data)?.to_str()?;
            long_name = Some(name.to_owned());
            continue;
        }
        let global_pax = member.header().entry_type().is_pax_global_extensions();
        if global_pax || member.header().entry_type().is_pax_local_extensions() {
            if long_name.is_some() { return Err("ambiguous tar metadata".into()); }
            if member.size() > 65536 {
                return Err("oversized bottle metadata".into());
            }
            let mut data = Vec::new();
            member.read_to_end(&mut data)?;
            check_pax_metadata(&data, global_pax)?;
            continue;
        }
        let header = member.header();
        let raw = header.path_bytes();
        let name = long_name.take();
        let path = match name.as_deref() { Some(name) => name, None => std::str::from_utf8(&raw)? };
        if header.entry_type().is_dir() && matches!(path, "." | "./") && member.size() == 0 {
            continue;
        }
        let filename = path.strip_prefix("./").unwrap_or(path);
        if header.entry_type().is_file()
            && filename
                .rsplit('/')
                .next()
                .is_some_and(|n| n.starts_with("._"))
        {
            let mut data = Vec::new();
            if member.size() > 65536 {
                return Err("oversized AppleDouble metadata".into());
            }
            member.read_to_end(&mut data)?;
            check_appledouble(&data)?;
            continue;
        }
        let relative = if let Some(root) = bottle_root {
            let directory = header.entry_type().is_dir() && member.size() == 0;
            let entry = filename.trim_end_matches('/');
            if directory
                && (entry == root || Some(entry) == root.split_once('/').map(|(rack, _)| rack))
            {
                continue;
            }
            let relative = entry
                .strip_prefix(root)
                .and_then(|suffix| suffix.strip_prefix('/'))
                .ok_or("unexpected bottle keg root")?;
            relative
        } else {
            filename.trim_end_matches('/')
        };
        if relative.split('/').count() > MAX_PATH_DEPTH {
            return Err("tar path exceeds depth limit".into());
        }
        if !crate::preparation::safe_path(relative) {
            return Err("unsafe tar member path".into());
        }
        if header.entry_type().is_dir() && member.size() == 0 {
            fs::create_dir_all(unpack.join(relative))?;
            continue;
        }
        fs::create_dir_all(unpack.join(relative).parent().unwrap())?;
        let size = member.size();
        if (bottle_root.is_some() || source_links) && header.entry_type().is_symlink() && size == 0 {
            let target = header.link_name()?.ok_or("missing archive link target")?.into_owned();
            // Only leading parents are allowed. Never ascend past the enclosing
            // archive directory, which Homebrew may strip after extraction.
            let mut depth = relative.split('/').count() - 1;
            let mut descending = false;
            for part in target.components() {
                match part {
                    std::path::Component::Normal(_) => descending = true,
                    std::path::Component::ParentDir if !descending && depth > usize::from(bottle_root.is_none()) => depth -= 1,
                    _ => return Err("unconfined source archive link".into()),
                }
            }
            let parent_alias = !descending && bottle_root.is_some() && depth > 0 && !target.as_os_str().is_empty();
            if !descending && !parent_alias { return Err("invalid source archive link".into()); }
            links.push((unpack.join(relative), target, parent_alias));
            continue;
        }
        if !header.entry_type().is_file()
            || size > zb_io::extraction::MAX_BOTTLE_FILE_BYTES
            || total + size > MAX_EXPANDED_BYTES
        {
            return Err("expected a bounded regular tar member".into());
        }
        total += size;
        let permissions = if header.mode()? & 0o111 != 0 {
            0o755
        } else {
            0o644
        };
        let mut file = File::create_new(unpack.join(relative))?;
        if std::io::copy(&mut member, &mut file)? != size {
            return Err("truncated tar member".into());
        }
        file.set_permissions(fs::Permissions::from_mode(permissions))?;
    }
    if long_name.is_some() { return Err("orphan GNU tar long name".into()); }
    // Every parent is already a real directory. Create links only after all payload writes.
    for (link, target, _) in &links {
        std::os::unix::fs::symlink(target, link)?;
    }
    if !links.is_empty() {
        let root = unpack.canonicalize()?;
        for (link, target, parent_alias) in links {
            let resolved = match link.canonicalize() {
                Ok(path) => path,
                // A missing sibling in a mutable source tree is confined by its real
                // parent. No archived payload or manifest is ever written through it.
                Err(e) if source_links && e.kind() == std::io::ErrorKind::NotFound &&
                    target.file_name().is_some_and(|name| target.as_os_str() == name) &&
                    fs::symlink_metadata(link.with_file_name(&target)).is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound) => continue,
                Err(error) => return Err(error.into()),
            };
            let ancestor = root.join(link.strip_prefix(unpack)?).starts_with(&resolved);
            if !resolved.starts_with(&root) || resolved == root || (ancestor && !parent_alias) {
                return Err(format!("invalid archive symlink {}", link.strip_prefix(unpack)?.display()).into());
            }
        }
    }
    // Consume bounded zero padding and verify the gzip trailer.
    let mut padding = Vec::new();
    tar.into_inner().take(65537).read_to_end(&mut padding)?;
    if padding.len() > 65536 || padding.iter().any(|&byte| byte != 0) {
        return Err("invalid trailing tar data".into());
    }
    Ok(())
}

/// Unprivileged local replay, using the shipping interpreter and no installer IPC.
/// Both the source and archive are supplied by the caller. The destination is new.
pub fn preview(name: &str, source: &Path, zip: &Path, destination: &Path) -> Result<()> {
    crate::integrated::require_normal_user()?;
    let store = store_name(name)
        .or_else(|| qualified(name).map(|_| name.to_owned()))
        .ok_or("invalid qualified formula")?;
    let temp = tempfile::tempdir()?;
    let mut jobs = Jobs::default();
    jobs.start(&temp.path().join("out"), &store)?;
    let job = jobs.jobs.get_mut(&store).unwrap();
    File::open(source)?
        .take(256 * 1024 + 1)
        .read_to_string(&mut job.source)?;
    if job.source.len() > 256 * 1024 {
        return Err("formula source exceeds limit".into());
    }
    let pin = hash(job.source.as_bytes());
    let mut package = job.package(&store, &pin[..40])?;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    runtime.block_on(super::build_dependencies::resolve_names(&mut package, &crate::catalog::Catalog::new()?))?;
    let mut archive = tempfile::tempfile_in(temp.path())?;
    let file = File::open(zip)?;
    let limit = zb_io::extraction::MAX_BOTTLE_FILE_BYTES;
    if file.metadata()?.len() > limit {
        return Err(format!("preview archive exceeds the {limit}-byte limit").into());
    }
    let mut input = file.take(limit + 1);
    let mut digest = Sha256::new();
    let mut buffer = [0; 65536];
    loop {
        let n = input.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        digest.update(&buffer[..n]);
        archive.write_all(&buffer[..n])?;
    }
    if archive.metadata()?.len() > limit
        || super::hex(&digest.finalize()) != package.archive()?.sha256
    {
        return Err("preview archive checksum mismatch".into());
    }
    fs::create_dir(destination)?;
    let node = |roots: &[String]| {
        let output = temp.path().join("out");
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
        runtime.block_on(crate::preparation::prepare(roots, &output, &mut Jobs::default()))?;
        super::build_dependencies::Closure::from_plan(&output)
    };
    job.install_archive(archive, &destination.join("keg"), &package, &mut Vec::new(), node)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn bulk_formula_preparation_keeps_dependency_workers_available() {
        let work = tempfile::tempdir().unwrap();
        let output = work.path().join("output");
        let mut jobs = Jobs::default();
        for index in 0..9 {
            let store = format!("formula.example.tap.tool{index}");
            jobs.start(&output, &store).unwrap();
        }
        jobs.reserve_dependencies(&output).unwrap();
        assert_eq!(jobs.jobs.len(), 9);
        assert_eq!(jobs.spares.len(), 3);
    }

    #[test]
    fn renamed_tap_snapshot_requires_one_root_at_the_pin() {
        let pin = format!("-{}", "a".repeat(40));
        let root = format!("renamed-repo{pin}");
        let mut prefix = None;
        assert_eq!(tap_snapshot_path(Path::new(&root), &pin, &mut prefix).unwrap(), Path::new(""));
        let member = format!("{root}/Formula/v.rb");
        assert_eq!(tap_snapshot_path(Path::new(&member), &pin, &mut prefix).unwrap(), Path::new("Formula/v.rb"));
        for invalid in [format!("other{pin}/v.rb"), format!("{root}/../outside"), format!("/{member}")] {
            assert!(tap_snapshot_path(Path::new(&invalid), &pin, &mut prefix).is_err());
        }
        for invalid in ["name-wrong-revision/v.rb".into(), format!("{pin}/v.rb"), format!("..{pin}/v.rb")] {
            assert!(tap_snapshot_path(Path::new(&invalid), &pin, &mut None).is_err());
        }
    }

    #[tokio::test]
    async fn download_size_is_checked_before_and_during_streaming() {
        use std::net::TcpListener;
        async fn response(headers: &str, body: &[u8]) -> reqwest::Response {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let address = listener.local_addr().unwrap();
            let mut reply = format!("HTTP/1.1 200 OK\r\nConnection: close\r\n{headers}\r\n\r\n").into_bytes();
            reply.extend_from_slice(body);
            std::thread::spawn(move || {
                let (mut socket, _) = listener.accept().unwrap();
                let mut request = [0; 1024];
                socket.read(&mut request).unwrap();
                socket.write_all(&reply).unwrap();
            });
            reqwest::Client::builder().no_proxy().build().unwrap()
                .get(format!("http://{address}/")).send().await.unwrap()
        }
        let mut output = tempfile::tempfile().unwrap();
        // The server closes without sending the advertised body. Reading it would yield a transport error.
        let oversized = response("Content-Length: 6", b"").await;
        let error = write_verified_download(oversized, "", &mut output, 5).await.unwrap_err();
        assert!(error.to_string().contains("6 bytes exceeds"));
        assert_eq!(output.metadata().unwrap().len(), 0);

        let length = (4u64 << 30) + 1;
        let large = response(&format!("Content-Length: {length}"), b"").await;
        let mut offered = None;
        let result = stream_verified(large, "", &mut output, MAX_DOWNLOAD_BYTES, |limit| {
            offered = Some(limit);
            Ok(())
        }).await;
        assert_eq!(offered, Some(length));
        assert!(result.is_err()); // The response body is deliberately truncated.

        let streamed = response("Transfer-Encoding: chunked", b"6\r\nabcdef\r\n0\r\n\r\n").await;
        let error = write_verified_download(streamed, "", &mut output, 5).await.unwrap_err();
        assert!(error.to_string().contains("exceeds the 5-byte limit"));
        let exact = response("Content-Length: 5", b"abcde").await;
        write_verified_download(exact, &hash(b"abcde"), &mut output, 5).await.unwrap();

        for (headers, body, expected_limit) in [
            ("Content-Length: 6", b"abcdef".as_slice(), 6),
            ("Transfer-Encoding: chunked", b"6\r\nabcdef\r\n0\r\n\r\n".as_slice(), 10),
        ] {
            let mut output = tempfile::tempfile().unwrap();
            let mut requests = Vec::new();
            stream_verified(response(headers, body).await, &hash(b"abcdef"), &mut output, 5, |limit| {
                requests.push(limit);
                Ok(())
            }).await.unwrap();
            assert_eq!(requests, [expected_limit]);
            assert_eq!(output.metadata().unwrap().len(), 6);
        }
        let mismatch = response("Content-Length: 6", b"abcdef").await;
        assert!(stream_verified(mismatch, &hash(b"abcdeg"), &mut output, 5, |_| Ok(())).await
            .unwrap_err().to_string().contains("checksum mismatch"));
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn source_resources_and_patches_track_the_selected_artifact() {
        let digest = "a".repeat(64);
        for declaration in [
            format!("resource \"extra\" do\n url \"https://example.org/extra.tar.gz\"\n sha256 \"{digest}\"\n end"),
            format!("patch do\n url \"https://example.org/fix.patch\"\n sha256 \"{digest}\"\n end"),
        ] {
            for (tag, compatible) in [("all", true), ("x86_64_linux", false)] {
                let work = tempfile::tempdir().unwrap();
                let store = "formula.example.tap.widget";
                let mut jobs = Jobs::default();
                jobs.start(&work.path().join("out"), store).unwrap();
                let job = jobs.jobs.get_mut(store).unwrap();
                job.source = format!(r#"class Widget < Formula
                  version "1"
                  url "https://example.org/widget.tar.gz"
                  sha256 "{digest}"
                  bottle do
                    sha256 cellar: :any_skip_relocation, {tag}: "{digest}"
                  end
                  {declaration}
                end"#);
                let result = job.package(store, &"1".repeat(40));
                if compatible {
                    assert!(result.unwrap().metadata["bottle_tag"].is_string());
                } else {
                    assert!(result.err().unwrap().to_string().contains("formula resources and patches require review"));
                }
            }
        }
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn build_only_xcode_requirement_tracks_the_selected_artifact() {
        for (bottle, build_only, passes) in [(false, true, false), (true, true, true), (true, false, false)] {
            let work = tempfile::tempdir().unwrap();
            let store = "formula.example.tap.widget";
            let mut jobs = Jobs::default();
            jobs.start(&work.path().join("out"), store).unwrap();
            let job = jobs.jobs.get_mut(store).unwrap();
            let requirement = if build_only { r#"["99.0", :build]"# } else { r#""99.0""# };
            let digest = "a".repeat(64);
            let pour = if bottle {
                format!("bottle do\n sha256 cellar: :any_skip_relocation, all: \"{digest}\"\n end")
            } else { String::new() };
            job.source = format!("class Widget < Formula\n version \"1\"\n url \"https://example.org/widget.tar.gz\"\n sha256 \"{digest}\"\n {pour}\n depends_on :xcode => {requirement}\nend");
            match job.package(store, &"1".repeat(40)) {
                Ok(pkg) => assert!(passes && pkg.metadata["bottle_tag"].is_string()),
                Err(error) => assert!(!passes && error.to_string().contains("requires Xcode >= 99.0"), "{error}"),
            }
        }
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn optional_hook_and_simple_cask() {
        let tarfile = || {
            let mut tar = tar::Builder::new(flate2::write::GzEncoder::new(tempfile::tempfile().unwrap(), flate2::Compression::fast()));
            for name in ["tool", "asset"] {
                let mut hdr = tar::Header::new_ustar();
                hdr.set_mode(0o755);
                hdr.set_size(3);
                hdr.set_cksum();
                tar.append_data(&mut hdr, name, &b"abc"[..]).unwrap();
            }
            let mut file = tar.into_inner().unwrap().finish().unwrap();
            file.rewind().unwrap();
            file
        };
        for (cask, approve) in [(false, false), (false, true), (true, false)] {
            let work = tempfile::tempdir().unwrap();
            let store = "formula.example.tools.widget";
            let mut jobs = Jobs::default();
            jobs.start(&work.path().join("out"), store).unwrap();
            let job = jobs.jobs.get_mut(store).unwrap();
            let locator = r#"version "1.0"
              url "https://example.org/widget.tar.gz"
              sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#;
            if cask {
                job.source_path = "Casks/widget.rb".into();
                job.source = format!("cask \"widget\" do\n{locator}\n binary \"tool\", target: \"widget\"\nend");
            } else {
                job.source = format!("class Widget < Formula\n{locator}\n def install\n bin.install \"tool\"\n end\n def post_install\n (prefix/\"marker\").write(\"selected\")\n end\nend");
            }
            let pkg = job.package(store, &"a".repeat(40)).unwrap();
            if approve {
                let body = pkg.metadata["post_install"].as_str().unwrap();
                assert!(body.trim_start().starts_with("def post_install"));
                assert!(!body.contains("def install"));
                job.approved_hook = Some(body.to_owned());
            }
            let stage = work.path().join("stage");
            job.install_archive(tarfile(), &stage, &pkg, &mut Vec::new(), |_| Err("unexpected dependency".into())).unwrap();
            assert_eq!(stage.join("marker").exists(), approve);
            if cask {
                assert_eq!(fs::read(stage.join("bin/widget")).unwrap(), b"abc");
                assert_eq!(fs::read(stage.join("libexec/asset")).unwrap(), b"abc");
            }
        }
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn resolves_computed_display_metadata() {
        let work = tempfile::tempdir().unwrap();
        let mut jobs = Jobs::default();
        let store = "formula.example.tools.widget";
        jobs.start(&work.path().join("out"), store).unwrap();
        let job = jobs.jobs.get_mut(store).unwrap();
        job.source = r##"class Widget < Formula
          project = "widget"
          desc "#{project.capitalize} command"
          homepage "https://example.org/" + project
          version "1.0"
          url "https://example.org/widget.zip"
          sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        end"##
            .into();
        let package = job.package(store, &"a".repeat(40)).unwrap();
        assert_eq!(package.metadata["desc"], "Widget command");
        assert_eq!(package.metadata["homepage"], "https://example.org/widget");
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn install_dependencies_track_the_selected_artifact() {
        for tag in ["all", "arm64_golden_gate", "arm64_tahoe", "x86_64_linux"] {
            let work = tempfile::tempdir().unwrap();
            let mut jobs = Jobs::default();
            let store = "formula.example.tools.widget";
            jobs.start(&work.path().join("out"), store).unwrap();
            let job = jobs.jobs.get_mut(store).unwrap();
            let digest = "a".repeat(64);
            job.source = format!(r#"class Widget < Formula
              version "1.0"
              url "https://example.org/widget.tar.gz"
              sha256 "{digest}"
              bottle do
                sha256 cellar: :any_skip_relocation, {tag}: "{digest}"
              end
              depends_on "required"
              depends_on "default-tool" => :recommended
              depends_on "extra" => :optional
              depends_on "builder" => [:build, :recommended]
              depends_on "compiler" => [:build, :test]
              depends_on "test-suite" => :test
            end"#);
            let package = job.package(store, &"a".repeat(40)).unwrap();
            assert_eq!(package.formula.dependencies, ["required", "default-tool"]);
            let tools = super::super::build_dependencies::roots(&package).unwrap();
            let expected = matches!(tag, "all" | "arm64_golden_gate").then_some(tag);
            assert_eq!(package.metadata["bottle_tag"].as_str(), expected, "{tag}");
            if expected.is_some() {
                assert!(tools.is_empty());
            } else {
                assert_eq!(tools, ["builder", "compiler"]);
            }
        }
    }

    #[test]
    #[ignore = "requires the signed Apple Silicon FormulaRuby runtime"]
    fn rejects_incompatible_arch_requirement() {
        let work = tempfile::tempdir().unwrap();
        let mut jobs = Jobs::default();
        let store = "formula.example.tools.widget";
        jobs.start(&work.path().join("out"), store).unwrap();
        let job = jobs.jobs.get_mut(store).unwrap();
        job.source = r#"class Widget < Formula
          version "1.0"
          url "https://example.org/widget.zip"
          sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
          depends_on arch: :x86_64
        end"#.into();
        let error = job.package(store, &"a".repeat(40)).err().expect("incompatible CPU");
        assert!(error.to_string().contains("requires x86_64 architecture"), "{error}");
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn formula_stages_configuration_and_runtime_directories() {
        let work = tempfile::tempdir().unwrap();
        let mut jobs = Jobs::default();
        let store = "formula.example.tools.widget@3";
        jobs.start(&work.path().join("out"), store).unwrap();
        let job = jobs.jobs.get_mut(store).unwrap();
        let root = job.root.path();
        fs::create_dir(root.join("archive")).unwrap();
        fs::create_dir(root.join("keg")).unwrap();
        let source = r#"class WidgetAT3 < Formula
          version "3.0"
          url "https://example.org/widget"
          def install
            (etc/"widget").mkpath
            (var/"widget/builds").mkpath
            (etc/"widget/config").write((var/"widget/builds").to_s)
          end
        end"#;
        job.install.take().unwrap().run(
            json!({"store": store, "source": source, "path": job.source_path}),
            || Ok(()),
        ).unwrap();
        let builds = root.join("keg/var").join(store).join("widget/builds");
        assert!(builds.is_dir());
        let config = root.join("keg/etc").join(store).join("widget/config");
        assert_eq!(fs::read_to_string(config).unwrap(), builds.to_str().unwrap());
    }

    #[test]
    #[ignore = "requires the signed FormulaRuby runtime"]
    fn forbidden_write_terminates_formula_before_review() {
        let work = tempfile::tempdir().unwrap();
        let target = work.path().join("outside-keg");
        let mut jobs = Jobs::default();
        let store = "formula.example.tools.widget";
        jobs.start(&work.path().join("out"), store).unwrap();
        let job = jobs.jobs.get_mut(store).unwrap();
        job.source = format!(
            r#"class Widget < Formula
          begin
            File.write("{target}", "unexpected")
          rescue SystemCallError
          end
          version "1.0"
          url "https://example.org/widget"
          sha256 "{sha}"
        end"#,
            target = target.display(),
            sha = "a".repeat(64)
        );
        let error = job
            .package(store, &"b".repeat(40))
            .err()
            .expect("write must abort");
        assert!(error.to_string().contains("SIGKILL"), "{error}");
        assert!(!target.exists());
    }

    #[tokio::test]
    async fn root_lookup_only_follows_a_missing_formula_in_the_same_snapshot() {
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};
        for status in [200, 404, 503] {
            let server = MockServer::start().await;
            Mock::given(path("/revision/Formula/tool.rb"))
                .respond_with(ResponseTemplate::new(status).set_body_string("preferred"))
                .expect(1)
                .mount(&server)
                .await;
            Mock::given(path("/revision/tool.rb"))
                .respond_with(ResponseTemplate::new(200).set_body_string("root"))
                .expect(if status == 404 { 1 } else { 0 })
                .mount(&server)
                .await;
            let catalog = crate::catalog::Catalog::for_update_test(server.uri());
            let result =
                pinned_formula_source(&catalog, &format!("{}/revision", server.uri()), "tool")
                    .await;
            match status {
                200 => assert_eq!(result.unwrap().1, "preferred"),
                404 => assert_eq!(result.unwrap().1, "root"),
                _ => assert!(result.is_err()),
            }
        }
    }

    #[tokio::test]
    async fn sharded_lookup_uses_the_same_snapshot() {
        use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};
        for (name, shard) in [("tool", "t"), ("libtool", "lib"), ("libexample", "l")] {
            let server = MockServer::start().await;
            Mock::given(path(format!("/revision/Formula/{shard}/{name}.rb")))
                .respond_with(ResponseTemplate::new(200).set_body_string("sharded"))
                .expect(1)
                .mount(&server)
                .await;
            let catalog = crate::catalog::Catalog::for_update_test(server.uri());
            let snapshot = format!("{}/revision", server.uri());
            assert_eq!(
                pinned_formula_source(&catalog, &snapshot, name)
                    .await
                    .unwrap(),
                (format!("Formula/{shard}/{name}.rb"), "sharded".into())
            );
            assert!(
                server
                    .received_requests()
                    .await
                    .unwrap()
                    .iter()
                    .all(|request| request.url.path().starts_with("/revision/"))
            );
        }
    }

    #[test]
    fn artifact_urls_validate_every_origin_and_redact_signed_queries() {
        for raw in [
            "http://example.com/file",
            "https://example.com:8443/file",
            "https://user@example.com/file",
            "https://127.0.0.1/file",
            "https://example.com/file#fragment",
        ] {
            assert!(validate_url(&reqwest::Url::parse(raw).unwrap()).is_err());
        }
        let url = reqwest::Url::parse("https://cdn.example.com/download?secret=123").unwrap();
        validate_url(&url).unwrap();
        assert_eq!(
            review_url(&url),
            "https://cdn.example.com/download?REDACTED"
        );
    }

    #[test]
    fn vendor_alias_requires_an_identical_installed_peer() {
        let temp = tempfile::tempdir().unwrap();
        let vendor = temp.path().join("vendor");
        let bin = temp.path().join("bin");
        fs::create_dir(&vendor).unwrap();
        fs::create_dir(&bin).unwrap();
        fs::write(vendor.join("tool"), b"original").unwrap();
        let digest = completion::binary_digest(&vendor.join("tool")).unwrap();
        for target in ["tool", "../other", "peer"] {
            let alias = vendor.join("alias");
            std::os::unix::fs::symlink(target, &alias).unwrap();
            fs::write(bin.join("tool"), b"changed").unwrap();
            assert!(stage_vendor_aliases(&vendor, &bin, "tool", digest).is_err());
            fs::copy(vendor.join("tool"), bin.join("tool")).unwrap();
            assert_eq!(
                stage_vendor_aliases(&vendor, &bin, "tool", digest).is_ok(),
                target == "tool"
            );
            if target == "tool" {
                assert_eq!(fs::read_link(bin.join("alias")).unwrap(), Path::new("tool"));
                fs::remove_file(bin.join("alias")).unwrap();
            }
            fs::remove_file(alias).unwrap();
        }
    }

    #[test]
    fn vendor_zip_preserves_paths_and_strips_only_a_single_wrapper() {
        use zip::write::SimpleFileOptions;
        for (members, expected) in [
            (vec!["release/", "release/tool"], vec!["tool"]),
            (vec!["release/tool", "release/docs"], vec!["tool", "docs"]),
            (vec!["tool"], vec!["tool"]),
            (
                vec!["release/tool", "other/docs"],
                vec!["release/tool", "other/docs"],
            ),
            (vec!["tool", "release/other"], vec!["tool", "release/other"]),
            (vec!["release/sub/tool"], vec!["sub/tool"]),
            (vec!["../tool"], vec![]),
            (vec!["/tool"], vec![]),
            (vec!["release/link"], vec![]),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let mut writer = zip::ZipWriter::new(tempfile::tempfile().unwrap());
            for path in members {
                let options = SimpleFileOptions::default().unix_permissions(0o755);
                if path.ends_with('/') {
                    writer.add_directory(path, options).unwrap();
                } else if path.ends_with("/link") {
                    writer.add_symlink(path, "tool", options).unwrap();
                } else {
                    writer.start_file(path, options).unwrap();
                    writer.write_all(b"test").unwrap();
                }
            }
            let result = unpack_zip(writer.finish().unwrap(), dir.path());
            assert_eq!(result.is_ok(), !expected.is_empty(), "{result:?}");
            for path in expected {
                assert_eq!(fs::read(dir.path().join(path)).unwrap(), b"test");
            }
        }
    }

    #[test]
    fn tar_links_resolve_after_payload_extraction() {
        for (target, valid) in [
            ("Versions/Current/tool", true),
            ("../missing", false),
            ("../../../outside", false),
            ("tool", false),
        ] {
            let mut tar = tar::Builder::new(Vec::new());
            for (path, destination) in [("bundle/tool", target), ("bundle/Versions/Current", "A")] {
                let mut header = tar::Header::new_ustar();
                header.set_entry_type(tar::EntryType::Symlink);
                header.set_size(0);
                tar.append_link(&mut header, path, destination).unwrap();
            }
            let mut file = tar::Header::new_ustar();
            file.set_size(1);
            file.set_mode(0o644);
            tar.append_data(&mut file, "bundle/Versions/A/tool", &b"x"[..]).unwrap();
            let bytes = tar.into_inner().unwrap();
            let root = tempfile::tempdir().unwrap();
            let result = extract_tar_stream(bytes.as_slice(), root.path(), None, true);
            assert_eq!(result.is_ok(), valid, "{target}: {result:?}");
            if valid { assert_eq!(fs::read(root.path().join("bundle/tool")).unwrap(), b"x"); }
        }
    }

    #[test]
    fn bottle_directory_alias_must_stay_below_the_keg_root() {
        for (target, valid) in [("..", true), ("../..", false), ("../../..", false)] {
            let mut tar = tar::Builder::new(Vec::new());
            let mut link = tar::Header::new_ustar();
            link.set_entry_type(tar::EntryType::Symlink);
            link.set_size(0);
            tar.append_link(&mut link, "tool/1/lib/platform/legacy", target).unwrap();
            let mut file = tar::Header::new_ustar();
            file.set_mode(0o644);
            file.set_size(1);
            tar.append_data(&mut file, "tool/1/lib/example", &b"x"[..]).unwrap();
            let bytes = tar.into_inner().unwrap();
            let root = tempfile::tempdir().unwrap();
            let result = extract_tar_stream(bytes.as_slice(), root.path(), Some("tool/1"), false);
            assert_eq!(result.is_ok(), valid, "{target}: {result:?}");
            if valid {
                assert_eq!(fs::read(root.path().join("lib/platform/legacy/example")).unwrap(), b"x");
            }
        }
    }

    #[test]
    fn gnu_long_names_use_the_same_path_checks_as_regular_members() {
        let suffix = "x".repeat(140);
        for (name, valid) in [(format!("wrapped/{suffix}"), true), (format!("wrapped/../{suffix}"), false)] {
            let mut tar = tar::Builder::new(Vec::new());
            let mut long = tar::Header::new_gnu();
            long.set_entry_type(tar::EntryType::GNULongName);
            long.set_size(name.len() as u64 + 1);
            tar.append_data(&mut long, "././@LongLink", format!("{name}\0").as_bytes()).unwrap();
            let mut file = tar::Header::new_ustar();
            file.set_size(1);
            file.set_mode(0o644);
            tar.append_data(&mut file, "truncated", &b"x"[..]).unwrap();
            let bytes = tar.into_inner().unwrap();
            let root = tempfile::tempdir().unwrap();
            assert_eq!(extract_tar_stream(bytes.as_slice(), root.path(), None, true).is_ok(), valid);
            if valid { assert_eq!(fs::read(root.path().join(name)).unwrap(), b"x"); }
        }
    }

    #[test]
    fn bottle_tar_requires_the_selected_keg_and_regular_payload_files() {
        for (path, kind, success) in [
            ("tool/1.0/bin/alias", tar::EntryType::Regular, true),
            ("tool/1.0/.brew/tool.rb", tar::EntryType::Regular, true),
            ("tool/1.0/.crates2.json", tar::EntryType::Regular, true),
            ("tool/1.0/.IRNBRU-RECEIPT.JSON", tar::EntryType::Regular, false),
            ("tool/1.1/bin/alias", tar::EntryType::Regular, false),
            ("other/1.0/bin/alias", tar::EntryType::Regular, false),
            ("tool/1.0/bin/alias", tar::EntryType::Symlink, false),
            ("tool/1.0/bin/alias", tar::EntryType::Link, false),
            ("tool/1.0/bin/._alias", tar::EntryType::Regular, false),
        ] {
            let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(
                tempfile::tempfile().unwrap(),
                flate2::Compression::fast(),
            ));
            let mut header = tar::Header::new_ustar();
            header.set_entry_type(kind);
            header.set_mode(0o755);
            header.set_size(1);
            builder.append_data(&mut header, path, &b"x"[..]).unwrap();
            let mut archive = builder.into_inner().unwrap().finish().unwrap();
            archive.rewind().unwrap();
            let dir = tempfile::tempdir().unwrap();
            let result = unpack_tar(archive, dir.path(), Some("tool/1.0"));
            assert_eq!(result.is_ok(), success, "{path} {kind:?}: {result:?}");
            if success {
                assert!(dir.path().join(path.strip_prefix("tool/1.0/").unwrap()).is_file());
            }
        }
    }

    #[test]
    fn local_pax_xattrs_use_binary_record_lengths() {
        let body = b"SCHILY.xattr.com.apple.cs.CodeSignature=\0\n\n\xff\n";
        let mut record = format!("{} ", body.len() + 3).into_bytes();
        record.extend_from_slice(body);
        assert!(check_pax_metadata(&record, false).is_ok());
        assert!(check_pax_metadata(&record, true).is_err());
        record.extend_from_slice(b"13 path=evil\n");
        assert!(check_pax_metadata(&record, false).is_err());
    }

    #[test]
    fn global_pax_comments_leave_member_paths_and_bytes_unchanged() {
        for (metadata, allowed) in [
            ("15 comment=git\n", true),
            ("15 comment=git\n13 path=evil\n", false),
            ("15 comment=git\n\n13 path=evil\n", false),
            ("99 comment=git\n", false),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(
                tempfile::tempfile().unwrap(), flate2::Compression::fast(),
            ));
            for (kind, name, data) in [
                (tar::EntryType::XGlobalHeader, "pax_global_header", metadata),
                (tar::EntryType::Regular, "src/.github/data", "payload"),
            ] {
                let mut header = tar::Header::new_ustar();
                header.set_entry_type(kind);
                header.set_size(data.len() as u64);
                header.set_mode(0o644);
                builder.append_data(&mut header, name, data.as_bytes()).unwrap();
            }
            let mut archive = builder.into_inner().unwrap().finish().unwrap();
            archive.rewind().unwrap();
            assert_eq!(unpack_tar(archive, dir.path(), None).is_ok(), allowed);
            assert!(!dir.path().join("pax_global_header").exists());
            if allowed {
                assert_eq!(fs::read(dir.path().join("src/.github/data")).unwrap(), b"payload");
            }
        }
    }

    #[test]
    fn vendor_tar_accepts_one_regular_copy_and_rejects_duplicates_and_links() {
        for (second, success) in [
            (None, true),
            (Some(tar::EntryType::Regular), false),
            (Some(tar::EntryType::Symlink), false),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let file = tempfile::tempfile().unwrap();
            let gz = flate2::write::GzEncoder::new(file, flate2::Compression::fast());
            let mut builder = tar::Builder::new(gz);
            for kind in std::iter::once(tar::EntryType::Regular).chain(second) {
                let mut h = tar::Header::new_ustar();
                h.set_size(0);
                h.set_mode(0o755);
                h.set_entry_type(kind);
                builder
                    .append_data(
                        &mut h,
                        if kind.is_file() { "tool" } else { "link" },
                        std::io::empty(),
                    )
                    .unwrap();
            }
            let mut archive = builder.into_inner().unwrap().finish().unwrap();
            archive.rewind().unwrap();
            assert_eq!(unpack_tar(archive, dir.path(), None).is_ok(), success);
        }
    }
}
