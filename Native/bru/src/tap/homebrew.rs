//! File-only vendor formulae. The network worker never evaluates Ruby and the
//! two Ruby processes have no network, approval descriptor or live prefix.
use super::{
    completion::{self, Runner, SHELLS},
    runtime::Runtime,
};
use crate::{
    Result,
    catalog::{Package, PackageSource, component},
    preparation::hash,
};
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

pub fn store_name(qualified: &str) -> Option<String> {
    let parts: Vec<_> = qualified.split('/').collect();
    if parts.len() != 3
        || !parts.iter().all(|s| {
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
    let name = store.strip_prefix("formula.")?.replace('.', "/");
    (store_name(&name).as_deref() == Some(store)).then_some(name)
}

struct Interpreter {
    child: Child,
    direct: bool,
    stdout: File,
    stderr: File,
}
impl Drop for Interpreter {
    fn drop(&mut self) {
        if self.direct && matches!(self.child.try_wait(), Ok(None)) {
            // Stop the main group on interruption. Homebrew can create child
            // groups; the disposable VM owns their lifetime.
            unsafe {
                libc::kill(-(self.child.id() as i32), libc::SIGKILL);
            }
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
impl Interpreter {
    fn start(runtime: &Runtime, job: &Path, store: &str, phase: &str) -> Result<Self> {
        let resources = runtime.library.parent().unwrap();
        let extension = resources.with_file_name("Frameworks").join("fiddle.bundle");
        let stdout = tempfile::tempfile_in(job)?;
        let stderr = tempfile::tempfile_in(job)?;
        let mut profile = include_str!("resolve.sb").to_owned();
        profile.push_str("\n(allow file-read-data (subpath (param \"RES\")))\n(allow file-read* file-map-executable (literal (param \"FIDDLE\")))");
        let direct = phase == "install" && cfg!(feature = "survey-direct-exec");
        if direct {
            profile.push_str(include_str!("survey-direct.sb"));
        }
        if phase == "install" {
            profile.push_str("\n(allow file-read-data (subpath (param \"ANSWERS\")) (subpath (param \"VENDOR\")))\n(allow file-write-create (subpath (param \"REQUESTS\")))\n(allow file-write-data (literal (param \"PYSIGNAL\")))");
            profile.push_str("\n(allow file-read-data file-write* (subpath (param \"ARCHIVE\")) (subpath (param \"KEG\")))\n(deny file-write-setugid)");
        }
        let mut cmd = Command::new("/usr/bin/sandbox-exec");
        for (key, path) in [
            ("RUBY", runtime.binary.clone()),
            ("RUBY_STDLIB", runtime.library.clone()),
            ("RES", resources.to_owned()),
            ("FIDDLE", extension),
            ("ARCHIVE", job.join("archive")),
            ("KEG", job.join("keg")),
            ("VENDOR", job.join("vendor")),
            (
                "TOOL",
                job.join("vendor").join(store.rsplit('.').next().unwrap()),
            ),
            ("ANSWERS", job.join("answers")),
            ("REQUESTS", job.join("requests")),
            ("PYSIGNAL", job.join("requests/python-options")),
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
        if phase == "python" {
            let tools = resources.join("python");
            let binary = tools.join("bin/python3.13");
            for (key, value) in [
                ("PYTHON", binary.clone()),
                ("TOOLS", tools.clone()),
                ("INPUTS", job.join("python-inputs")),
                ("WORK", job.join("python-work")),
                ("SIGNAL", job.join("requests/python-options")),
            ] {
                cmd.arg("-D").arg(format!("{key}={}", value.display()));
            }
            cmd.arg("-p")
                .arg(include_str!("python/build.sb"))
                .arg(binary)
                .arg("-IBS")
                .arg(tools.join("build.py"))
                .arg(job)
                .arg(store);
        } else {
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
                .arg(if direct { "direct-install" } else { phase })
                .arg(xcode.unwrap_or_default());
        }
        cmd.env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", "/var/empty")
            .current_dir("/")
            .stdin(Stdio::piped())
            .stdout(stdout.try_clone()?)
            .stderr(stderr.try_clone()?);
        if direct {
            cmd.process_group(0);
        }
        unsafe {
            let file_limit = if phase == "resolve" {
                65536
            } else {
                zb_io::extraction::MAX_BOTTLE_FILE_BYTES
            };
            cmd.pre_exec(move || {
                for fd in 3..libc::getdtablesize() {
                    libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
                }
                for (kind, limit) in [(libc::RLIMIT_CPU, 20), (libc::RLIMIT_FSIZE, file_limit)] {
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
            direct,
            stdout,
            stderr,
        })
    }

    fn evaluate(self, source: &str, poll: impl FnMut() -> Result<()>) -> Result<Vec<u8>> {
        self.run(json!({"source":source}), poll)
    }
    fn run(mut self, input: Value, mut poll: impl FnMut() -> Result<()>) -> Result<Vec<u8>> {
        let mut pipe = self.child.stdin.take().unwrap();
        pipe.write_all(&serde_json::to_vec(&input)?)?;
        drop(pipe);
        let start = Instant::now();
        let status = loop {
            if let Some(status) = self.child.try_wait()? {
                break status;
            }
            poll()?;
            if start.elapsed() > Duration::from_secs(40) {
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
            return Err(format!("sandboxed formula failed: {}", diagnostic.trim()).into());
        }
        if self.stdout.metadata()?.len() > 64 * 1024 {
            return Err("formula output exceeds limit".into());
        }
        self.stdout.rewind()?;
        let mut bytes = Vec::new();
        self.stdout.read_to_end(&mut bytes)?;
        Ok(bytes)
    }
}

pub struct Job {
    root: tempfile::TempDir,
    resolve: Option<Interpreter>,
    install: Option<Interpreter>,
    source: String,
    name: String,
    python: Option<Interpreter>,
    completions: BTreeMap<&'static str, Runner>,
}
#[derive(Default)]
pub struct Jobs {
    jobs: BTreeMap<String, Job>,
    runtime: Option<Runtime>,
}
impl Jobs {
    pub fn start(&mut self, output: &Path, store: &str) -> Result<()> {
        if self.jobs.contains_key(store) {
            return Ok(());
        }
        if self.jobs.len() >= 8 {
            return Err("too many formula runtimes in one transaction".into());
        }
        let parent = std::path::absolute(output)?
            .parent()
            .ok_or("missing job parent")?
            .canonicalize()?;
        #[cfg(feature = "survey-direct-exec")]
        if self.runtime.is_none() {
            let vm = Command::new("/usr/sbin/sysctl")
                .args(["-n", "kern.hv_vmm_present"])
                .output()?;
            if !vm.status.success() || vm.stdout != b"1\n" {
                return Err("direct execution survey requires a disposable VM".into());
            }
        }
        let runtime = match &self.runtime {
            Some(r) => r,
            None => self.runtime.insert(Runtime::open_in(&parent)?),
        };
        let root = tempfile::Builder::new()
            .permissions(fs::Permissions::from_mode(0o700))
            .tempdir_in(parent)?;
        let resolve = Interpreter::start(runtime, root.path(), store, "resolve")?;
        let install = Interpreter::start(runtime, root.path(), store, "install")?;
        let name = qualified(store)
            .ok_or("invalid formula store")?
            .rsplit('/')
            .next()
            .unwrap()
            .to_owned();
        let mut completions = BTreeMap::new();
        for dir in [
            "vendor",
            "answers",
            "requests",
            "python-work",
            "python-inputs",
        ] {
            fs::create_dir(root.path().join(dir))?;
        }
        for shell in SHELLS
            .into_iter()
            .filter(|_| !cfg!(feature = "survey-direct-exec"))
        {
            completions.insert(
                shell,
                Runner::start(root.path(), store, &root.path().join("vendor"), shell)?,
            );
        }
        self.jobs.insert(
            store.into(),
            Job {
                python: Some(Interpreter::start(runtime, root.path(), store, "python")?),
                root,
                name,
                completions,
                resolve: Some(resolve),
                install: Some(install),
                source: String::new(),
            },
        );
        Ok(())
    }
    pub async fn resolve(&mut self, catalog: &mut crate::catalog::Catalog) -> Result<()> {
        for (store, job) in &mut self.jobs {
            let name = qualified(store).ok_or("invalid formula identity")?;
            let parts: Vec<_> = name.split('/').collect();
            let repo = format!("{}/homebrew-{}", parts[0], parts[1]);
            let (canonical, rev) = catalog.tap_head(&repo).await?;
            let snapshot = format!("https://raw.githubusercontent.com/{canonical}/{rev}");
            job.source = pinned_formula_source(catalog, &snapshot, parts[2]).await?;
            catalog
                .dynamic
                .insert(store.clone(), job.package(store, &rev)?);
        }
        Ok(())
    }
    pub async fn prepare(&mut self, package: &Package, stage: &Path) -> Result<()> {
        let job = self
            .jobs
            .get_mut(&package.formula.name)
            .ok_or("missing formula job")?;
        let archive = package.archive()?;
        let path = job.root.path();
        let mut download = tempfile::tempfile_in(path)?;
        let url = reqwest::Url::parse(&archive.url)?;
        let is_tar = url.path().ends_with(".tar.gz");
        download_verified(url, &archive.sha256, &mut download, 256 << 20).await?;
        if let Some(resources) = package.metadata["python_resources"].as_array() {
            for (index, resource) in resources.iter().enumerate() {
                let mut file =
                    File::create_new(path.join("python-inputs").join(index.to_string()))?;
                download_verified(
                    reqwest::Url::parse(resource["url"].as_str().unwrap())?,
                    resource["sha256"].as_str().unwrap(),
                    &mut file,
                    32 << 20,
                )
                .await?;
            }
        }
        job.install_archive(download, stage, is_tar, package)
    }
}

async fn download_verified(
    url: reqwest::Url,
    sha: &str,
    download: &mut File,
    limit: usize,
) -> Result<()> {
    let mut response = artifact_request(&url).await?;
    let mut origin = url;
    if response.status() == reqwest::StatusCode::MOVED_PERMANENTLY {
        let location = response
            .headers()
            .get(reqwest::header::LOCATION)
            .ok_or("missing release redirect")?
            .to_str()?;
        if let Some(moved) = moved_github_release(&origin, location) {
            origin = moved;
            response = artifact_request(&origin).await?;
        }
    }
    if response.status().is_redirection() {
        let location = response
            .headers()
            .get(reqwest::header::LOCATION)
            .ok_or("missing release redirect location")?
            .to_str()?;
        let asset = github_release_redirect(&origin, location)?;
        response = artifact_request(&asset).await?;
    }
    if !response.status().is_success() {
        return Err(format!("artifact download returned {}", response.status()).into());
    }
    let mut bytes = 0;
    let mut digest = Sha256::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(reqwest::Error::without_url)?
    {
        bytes += chunk.len();
        if bytes > limit {
            return Err("vendor archive exceeds limit".into());
        }
        digest.update(&chunk);
        download.write_all(&chunk)?;
    }
    if super::hex(&digest.finalize()) != sha {
        return Err("vendor archive checksum mismatch".into());
    }
    Ok(())
}

async fn pinned_formula_source(
    catalog: &crate::catalog::Catalog,
    snapshot: &str,
    name: &str,
) -> Result<String> {
    let initial = name.chars().next().ok_or("empty formula name")?;
    let mut paths = vec![format!("Formula/{name}.rb"), format!("{name}.rb")];
    if name.starts_with("lib") {
        paths.push(format!("Formula/lib/{name}.rb"));
    }
    paths.push(format!("Formula/{initial}/{name}.rb"));
    for path in paths {
        if let Some(source) = catalog
            .text(&format!("{snapshot}/{path}"), 256 * 1024)
            .await?
        {
            return Ok(source);
        }
    }
    Err("formula not found at pinned tap revision".into())
}

// Pin DNS separately for each hop. Neither request uses a proxy, credentials or automatic redirects.
async fn artifact_request(url: &reqwest::Url) -> Result<reqwest::Response> {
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
                    && !(a[0] == 192 && a[1] == 0)
            }
            _ => false,
        })
        .collect();
    if addrs.is_empty() {
        return Err("no public IPv4 artifact address".into());
    }
    let client = reqwest::Client::builder()
        .use_preconfigured_tls((*zb_io::network::shared_tls_config()).clone())
        .https_only(true)
        .no_proxy()
        .resolve_to_addrs(domain, &addrs)
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(30))
        .read_timeout(Duration::from_secs(60))
        .timeout(Duration::from_secs(600))
        .build()?;
    Ok(client
        .get(url.clone())
        .send()
        .await
        .map_err(reqwest::Error::without_url)?)
}

// A transferred repository can redirect once on GitHub before the normal asset redirect.
fn moved_github_release(origin: &reqwest::Url, location: &str) -> Option<reqwest::Url> {
    let target = reqwest::Url::parse(location).ok()?;
    let parts = |url: &reqwest::Url| -> Option<Vec<String>> {
        if url.scheme() != "https"
            || url.host_str() != Some("github.com")
            || url.port().is_some()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return None;
        }
        let segments: Vec<_> = url.path_segments()?.map(str::to_owned).collect();
        (segments.len() == 6
            && segments[2] == "releases"
            && segments[3] == "download"
            && segments.iter().all(|s| !s.is_empty()))
        .then_some(segments)
    };
    (parts(origin)?[2..] == parts(&target)?[2..]).then_some(target)
}

fn github_release_redirect(origin: &reqwest::Url, location: &str) -> Result<reqwest::Url> {
    let parts: Vec<_> = origin.path().trim_start_matches('/').split('/').collect();
    let target = reqwest::Url::parse(location)?;
    if origin.host_str() != Some("github.com")
        || !matches!(parts.as_slice(), [owner, repo, "releases", "download", tag, asset]
            if [owner, repo, tag, asset].iter().all(|s| !s.is_empty()))
        || target.scheme() != "https"
        || target.host_str() != Some("release-assets.githubusercontent.com")
        || target.port().is_some()
        || !target.username().is_empty()
        || target.password().is_some()
        || target.fragment().is_some()
        || location.len() > 8192
    {
        return Err("unexpected GitHub release redirect".into());
    }
    Ok(target)
}

impl Job {
    fn package(&mut self, store: &str, rev: &str) -> Result<Package> {
        let mut model: Value = serde_json::from_slice(
            &self
                .resolve
                .take()
                .unwrap()
                .evaluate(&self.source, || Ok(()))?,
        )?;
        let version = model["version"]
            .as_str()
            .ok_or("missing version")?
            .to_owned();
        component(&version)?;
        let url = model["url"].as_str().ok_or("missing URL")?.to_owned();
        let parsed = reqwest::Url::parse(&url)?;
        if parsed.scheme() != "https"
            || parsed.domain().is_none()
            || parsed.port().is_some()
            || !parsed.username().is_empty()
            || parsed.password().is_some()
            || parsed.fragment().is_some()
            || !(parsed.path().ends_with(".zip") || parsed.path().ends_with(".tar.gz"))
            || url.len() > 2048
        {
            return Err("formula requires an HTTPS vendor ZIP or tar.gz".into());
        }
        let sha = model["sha256"]
            .as_str()
            .ok_or("missing archive checksum")?
            .to_owned();
        if sha.len() != 64 || !sha.bytes().all(|c| c.is_ascii_hexdigit()) || version.len() > 100 {
            return Err("unsupported formula identity or conflicts".into());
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
            if resources.len() > 16
                || !dependencies.iter().any(|d| d == "python@3.13")
                || !parsed.path().ends_with(".tar.gz")
            {
                return Err("unsupported Python source distribution".into());
            }
            for resource in resources {
                let url =
                    reqwest::Url::parse(resource["url"].as_str().ok_or("missing resource URL")?)?;
                let sha = resource["sha256"]
                    .as_str()
                    .ok_or("missing resource digest")?;
                if url.scheme() != "https"
                    || url.domain().is_none()
                    || url.port().is_some()
                    || !url.username().is_empty()
                    || url.password().is_some()
                    || url.fragment().is_some()
                    || !url.path().ends_with(".tar.gz")
                    || sha.len() != 64
                    || !sha.bytes().all(|b| b.is_ascii_hexdigit())
                {
                    return Err("unsupported Python resource".into());
                }
            }
        }
        for dep in &dependencies {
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
        model["revision"] = rev.into();
        model["formula_sha256"] = hash(self.source.as_bytes()).into();
        let formula = serde_json::from_value(
            json!({"name":store,"versions":{"stable":version},"dependencies":dependencies,"bottle":{"stable":{"files":{}}}}),
        )?;
        Ok(Package {
            formula,
            metadata: model,
            source: PackageSource::Formula(zb_core::SelectedBottle {
                url,
                sha256: sha,
                tag: format!("commit-{rev}"),
                cellar: None,
            }),
        })
    }
    fn install_archive(
        &mut self,
        mut download: File,
        stage: &Path,
        is_tar: bool,
        package: &Package,
    ) -> Result<()> {
        let path = self.root.path();
        download.rewind()?;
        if package.metadata["bottle_tag"].is_string() {
            if !is_tar {
                return Err("expected a gzip bottle".into());
            }
            let keg = path.join("keg");
            fs::create_dir(&keg)?;
            let root = format!("{}/{}", self.name, package.formula.effective_version());
            unpack_tar(download, &keg, Some(&root))?;
            crate::preparation::reject_build_paths(&keg, &[], "/opt/homebrew")?;
            fs::rename(keg, stage)?;
            return Ok(());
        }
        let unpack = path.join("archive");
        fs::create_dir(&unpack)?;
        let python = package.metadata["python_resources"].as_array();
        if python.is_some() {
            unpack_sdist(download, &unpack)?;
        } else if is_tar {
            unpack_tar(download, &unpack, None)?;
        } else {
            unpack_zip(download, &unpack)?;
        }
        let keg = path.join("keg");
        fs::create_dir(&keg)?;
        // Snapshot the literal archive member before Ruby can modify its working copy.
        let member = unpack.join(&self.name);
        let digest = if member.is_file() && member.metadata()?.permissions().mode() & 0o111 != 0 {
            let executable = path.join("vendor").join(&self.name);
            fs::copy(&member, &executable)?;
            fs::set_permissions(&executable, fs::Permissions::from_mode(0o555))?;
            Some(completion::binary_digest(&executable)?)
        } else {
            None
        };
        let mut built_python = false;
        self.install
            .take()
            .ok_or("formula job already consumed")?
            .evaluate(&self.source, || {
                if !built_python && fs::symlink_metadata(path.join("requests/python")).is_ok() {
                    let count = python.ok_or("unexpected Python build")?.len();
                    self.python
                        .take()
                        .ok_or("Python builder already consumed")?
                        .run(json!({"count":count}), || Ok(()))?;
                    File::create_new(path.join("answers/python"))?;
                    built_python = true;
                }
                for shell in SHELLS {
                    // Request files are untrusted signals. Never open or follow them.
                    if !self.completions.contains_key(shell)
                        || fs::symlink_metadata(path.join("requests").join(shell)).is_err()
                    {
                        continue;
                    }
                    let mut trigger = vec![1];
                    trigger.extend(digest.ok_or("no verified completion executable")?);
                    let mut runner = self.completions.remove(shell).unwrap();
                    let output = runner.run(shell, &trigger)?;
                    let mut answer = tempfile::NamedTempFile::new_in(path)?;
                    std::io::copy(output, answer.as_file_mut())?;
                    answer.persist_noclobber(path.join("answers").join(shell))?;
                }
                Ok(())
            })?;
        if python.is_some() && !built_python {
            return Err("virtualenv build was not requested".into());
        }
        if !fs::symlink_metadata(&keg)?.is_dir() {
            return Err("invalid formula output root".into());
        }
        for (index, e) in walkdir::WalkDir::new(&keg)
            .follow_root_links(false)
            .into_iter()
            .enumerate()
        {
            let e = e?;
            if index > 512 || e.depth() > 9 {
                return Err("formula output exceeds the file-only profile".into());
            }
            if built_python && e.file_type().is_symlink() {
                let rel = e.path().strip_prefix(&keg)?;
                let target = fs::read_link(e.path())?;
                if ([
                    "libexec/bin/python",
                    "libexec/bin/python3",
                    "libexec/bin/python3.13",
                ]
                .iter()
                .any(|p| rel == Path::new(p))
                    && target == Path::new("/opt/bru/opt/python@3.13/bin/python3.13"))
                    || (rel.parent() == Some(Path::new("bin"))
                        && target == Path::new("../libexec/bin").join(e.file_name()))
                {
                    continue;
                }
            }
            if e.file_type().is_symlink() && e.path().parent() == Some(keg.join("bin").as_path()) {
                let name = e.file_name();
                let target = keg.join("libexec").join(name);
                if fs::read_link(e.path())? == Path::new("../libexec").join(name)
                    && target.canonicalize()? == target
                    && fs::symlink_metadata(&target)?.is_file()
                    && target.metadata()?.mode() & 0o111 != 0
                {
                    continue;
                }
            }
            if !e.file_type().is_dir() && !(e.file_type().is_file() && e.metadata()?.nlink() == 1) {
                return Err("unsupported formula output type".into());
            }
            // Shells source completion files. Vendor archive modes sometimes mark them executable.
            let relative = e.path().strip_prefix(&keg)?;
            if e.file_type().is_file()
                && relative.parent() == Some(Path::new("bin"))
                && e.metadata()?.len() < 4096
            {
                let target = keg.join("libexec").join(e.file_name());
                let launcher =
                    |path: &Path| format!("#!/bin/bash\nexec \"{}\" \"$@\"\n", path.display());
                if fs::read(e.path())? == launcher(&target).as_bytes() {
                    if target.canonicalize()? != target
                        || !target.is_file()
                        || target.metadata()?.mode() & 0o111 == 0
                    {
                        return Err("invalid formula launcher target".into());
                    }
                    let stable = Path::new("/opt/bru/opt")
                        .join(&package.formula.name)
                        .join("libexec")
                        .join(e.file_name());
                    fs::write(e.path(), launcher(&stable))?;
                }
            }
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
        if cfg!(feature = "survey-direct-exec")
            && let Some(digest) = digest
        {
            stage_vendor_aliases(&path.join("vendor"), &keg.join("bin"), &self.name, digest)?;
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
        if entry.file_name() == name {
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
        if index >= 8192 || total > 128 << 20 {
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
    if zip.len() > 256 {
        return Err("too many vendor ZIP members".into());
    }
    let mut total = 0u64;
    for i in 0..zip.len() {
        let mut member = zip.by_index(i)?;
        let path = member.name()?.into_owned();
        let relative = path.strip_suffix('/').unwrap_or(&path);
        if relative.split('/').count() > 8 {
            return Err("ZIP path exceeds depth limit".into());
        }
        for part in relative.split('/') {
            component(part)?;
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
        if mode & 0o170000 != 0o100000 || member.size() > zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
            return Err("expected a bounded regular ZIP member".into());
        }
        total += member.size();
        if total > 512 << 20 {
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
fn unpack_tar(download: File, unpack: &Path, bottle_root: Option<&str>) -> Result<()> {
    let mut tar = tar::Archive::new(flate2::read::MultiGzDecoder::new(download));
    let mut total = 0u64;
    for (index, member) in tar.entries()?.raw(true).enumerate() {
        if index >= 256 {
            return Err("too many vendor tar members".into());
        }
        let mut member = member?;
        if member.header().entry_type().is_pax_local_extensions() {
            if member.size() > 65536 {
                return Err("oversized bottle metadata".into());
            }
            let mut data = Vec::new();
            member.read_to_end(&mut data)?;
            // Consume only timestamps and extended attributes. Path and size overrides
            // change the meaning of the following raw header and require separate support.
            for record in tar::PaxExtensions::new(&data) {
                let record = record?;
                let key = record.key()?;
                if !(key == "SCHILY.fflags" && record.value_bytes() == b"compressed")
                    && !matches!(key, "mtime" | "atime" | "ctime")
                    && !matches!(
                        key,
                        "LIBARCHIVE.xattr.com.apple.provenance"
                            | "SCHILY.xattr.com.apple.provenance"
                    )
                {
                    return Err("unsupported bottle PAX metadata".into());
                }
            }
            continue;
        }
        let header = member.header();
        let raw = header.path_bytes();
        let path = std::str::from_utf8(&raw)?;
        if header.entry_type().is_dir() && matches!(path, "." | "./") && member.size() == 0 {
            continue;
        }
        let filename = path.strip_prefix("./").unwrap_or(path);
        let relative = if let Some(root) = bottle_root {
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
        if relative.split('/').count() > 8 {
            return Err("tar path exceeds depth limit".into());
        }
        for part in relative.split('/') {
            component(part)?;
        }
        if header.entry_type().is_dir() && member.size() == 0 {
            fs::create_dir_all(unpack.join(relative))?;
            continue;
        }
        fs::create_dir_all(unpack.join(relative).parent().unwrap())?;
        let size = member.size();
        if !header.entry_type().is_file()
            || size > zb_io::extraction::MAX_BOTTLE_FILE_BYTES
            || total + size > 512 << 20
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
pub fn preview(qualified: &str, source: &Path, zip: &Path, destination: &Path) -> Result<()> {
    crate::integrated::require_normal_user()?;
    let store = store_name(qualified).ok_or("invalid qualified formula")?;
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
    let package = job.package(&store, &pin[..40])?;
    let mut archive = tempfile::tempfile_in(temp.path())?;
    let mut input = File::open(zip)?.take((256 << 20) + 1);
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
    if archive.metadata()?.len() > 256 << 20
        || super::hex(&digest.finalize()) != package.archive()?.sha256
    {
        return Err("preview archive checksum mismatch".into());
    }
    fs::create_dir(destination)?;
    job.install_archive(
        archive,
        &destination.join("keg"),
        reqwest::Url::parse(&package.archive()?.url)?
            .path()
            .ends_with(".tar.gz"),
        &package,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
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
        end"##.into();
        let package = job.package(store, &"a".repeat(40)).unwrap();
        assert_eq!(package.metadata["desc"], "Widget command");
        assert_eq!(package.metadata["homepage"], "https://example.org/widget");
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
                200 => assert_eq!(result.unwrap(), "preferred"),
                404 => assert_eq!(result.unwrap(), "root"),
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
            assert_eq!(pinned_formula_source(&catalog, &snapshot, name).await.unwrap(), "sharded");
            assert!(server.received_requests().await.unwrap().iter()
                .all(|request| request.url.path().starts_with("/revision/")));
        }
    }

    #[test]
    fn repository_move_preserves_release_and_asset() {
        let origin =
            reqwest::Url::parse("https://github.com/old/repo/releases/download/v1/tool.tar.gz")
                .unwrap();
        let moved = "https://github.com/new/repo/releases/download/v1/tool.tar.gz";
        assert_eq!(
            moved_github_release(&origin, moved).unwrap().as_str(),
            moved
        );
        for other in [
            moved.replace("/v1/", "/v2/"),
            moved.replace("tool.tar.gz", "other.tar.gz"),
            moved.replace("github.com", "example.com"),
            format!("{moved}?token=a"),
        ] {
            assert!(moved_github_release(&origin, &other).is_none());
        }
    }

    #[test]
    fn only_github_release_downloads_can_redirect_to_the_asset_host() {
        let release =
            reqwest::Url::parse("https://github.com/org/tool/releases/download/v1/tool.tar.gz")
                .unwrap();
        let asset = "https://release-assets.githubusercontent.com/asset?token=test";
        assert!(github_release_redirect(&release, asset).is_ok());
        for target in [
            "https://example.com/asset",
            "http://release-assets.githubusercontent.com/a",
            "https://release-assets.githubusercontent.com:8443/a",
            "https://user@release-assets.githubusercontent.com/a",
        ] {
            assert!(github_release_redirect(&release, target).is_err());
        }
        for origin in [
            "https://example.com/org/tool/releases/download/v1/tool.tar.gz",
            "https://github.com/org/tool",
        ] {
            assert!(github_release_redirect(&reqwest::Url::parse(origin).unwrap(), asset).is_err());
        }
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
    fn bottle_tar_requires_the_selected_keg_and_regular_payload_files() {
        for (path, kind, success) in [
            ("tool/1.0/bin/alias", tar::EntryType::Regular, true),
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
            assert_eq!(dir.path().join("bin/alias").exists(), success);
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
