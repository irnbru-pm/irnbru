//! Enrolled vendor archives. Both the source and its revision travel in the signed worker.
use crate::{
    Result,
    catalog::{Package, PackageSource},
};
use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Seek, Write},
    os::unix::fs::PermissionsExt,
    path::Path,
    process::{Command, Stdio},
    sync::OnceLock,
};

pub mod completion;
pub mod invocation;
mod runtime;
pub mod homebrew;
mod tart;
mod popular;

const HASHICORP_REVISION: &str = "2ff7b5689710d69253c25f3a8d81abf68e37ec7f";

const AWS_REVISION: &str = "3072b7a2daaac962100928cbd17cab166c668fe6";
const SELECTOR_INPUTS: &[(&str, &str)] = &[
    (
        "ConfigProvider/config_provider.rb",
        include_str!("aws/ConfigProvider/config_provider.rb"),
    ),
    (
        "bottle-configs/ec2-instance-selector.json",
        include_str!("aws/bottle-configs/ec2-instance-selector.json"),
    ),
];

pub struct TapFormula {
    pub qualified: &'static str,
    pub store: &'static str,
    pub(crate) name: &'static str,
    source: &'static str,
    pub revision: &'static str,
    release: Release,
    model: OnceLock<Value>,
}

#[derive(Clone, Copy)]
enum Release {
    Popular(&'static popular::Pin),
    HashiCorpZip,
    AwsRunnerTar,
    AwsSelectorTar,
    MongoToolsZip,
    OpenAIToolsTar,
    ReviewedTar,
    ReviewedZip,
}

macro_rules! enroll {
    ($name:literal) => {
        TapFormula {
            qualified: concat!("hashicorp/tap/", $name),
            store: concat!("tap.hashicorp.", $name),
            name: $name,
            revision: HASHICORP_REVISION,
            release: Release::HashiCorpZip,
            source: include_str!(concat!($name, ".rb")),
            model: OnceLock::new(),
        }
    };
}

macro_rules! openai {
    ($name:literal, $release:ident) => {
        TapFormula {
            qualified: concat!("openai/tools/", $name),
            store: concat!("tap.openai.", $name),
            name: $name,
            revision: "759ebc58d02ea86a07763335ff1a800ebf4411f6",
            release: Release::$release,
            source: include_str!(concat!($name, ".rb")),
            model: OnceLock::new(),
        }
    };
}

static FORMULAE: [TapFormula; 11] = [
    enroll!("terraform"),
    enroll!("terraform-ls"),
    enroll!("packer"),
    openai!("tunnel-client", ReviewedZip),
    openai!("orchard", ReviewedTar),
    openai!("tart", ReviewedTar),
    openai!("tart-guest-agent", OpenAIToolsTar),
    openai!("softnet", OpenAIToolsTar),
    TapFormula {
        qualified: "aws/tap/codecatalyst-runner-cli",
        store: "tap.aws.codecatalyst-runner-cli",
        name: "codecatalyst-runner-cli",
        revision: AWS_REVISION,
        release: Release::AwsRunnerTar,
        source: include_str!("codecatalyst-runner-cli.rb"),
        model: OnceLock::new(),
    },
    TapFormula {
        qualified: "aws/tap/ec2-instance-selector",
        store: "tap.aws.ec2-instance-selector",
        name: "ec2-instance-selector",
        revision: AWS_REVISION,
        release: Release::AwsSelectorTar,
        source: include_str!("aws/Formula/ec2-instance-selector.rb"),
        model: OnceLock::new(),
    },
    TapFormula {
        qualified: "mongodb/brew/mongodb-database-tools",
        store: "tap.mongodb.mongodb-database-tools",
        name: "mongodb-database-tools",
        revision: "4e444dc0996df74808e8e4b61c475c25bb673a24",
        release: Release::MongoToolsZip,
        source: include_str!("mongodb-database-tools.rb"),
        model: OnceLock::new(),
    },
];

pub fn by_store(store: &str) -> Option<&'static TapFormula> {
    FORMULAE.iter().chain(popular::FORMULAE.iter()).find(|formula| formula.store == store)
}

pub fn canonical_qualified(name: &str) -> &str {
    match name {
        "steipete/tap/gogcli" => "openclaw/tap/gogcli",
        "steipete/tap/wacli" => "openclaw/tap/wacli",
        "steipete/tap/goplaces" => "openclaw/tap/goplaces",
        "yakitrak/yakitrak/obsidian-cli" => "yakitrak/yakitrak/notesmd-cli",
        _ => name,
    }
}

pub fn by_qualified(name: &str) -> Option<&'static TapFormula> {
    let name = canonical_qualified(name);
    FORMULAE.iter().chain(popular::FORMULAE.iter()).find(|formula| formula.qualified == name)
}

impl TapFormula {
    // Before entering the download sandbox, evaluate only the embedded revision in
    // a separate, read-only sandbox. Ruby has no approval channel, archive or keg.
    pub fn resolve(&'static self) -> Result<&'static Value> {
        if let Some(model) = self.model.get() {
            return Ok(model);
        }
        if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
            return Err("tap support requires Apple Silicon".into());
        }
        let runtime = runtime::Runtime::open()?;
        let mut ruby = Command::new("/usr/bin/sandbox-exec");
        ruby.arg("-D").arg(format!("RUBY={}", runtime.binary.display()))
            .arg("-D").arg(format!("RUBY_STDLIB={}", runtime.library.display()))
            .env_clear()
            .env("HOME", "/var/empty")
            .env("IRNBRU_TAP", self.qualified.rsplit_once('/').unwrap().0);
        #[cfg(target_os = "macos")]
        ruby.env("IRNBRU_MACOS_MAJOR", zb_core::macos_major_version()
            .ok_or("unable to identify host macOS release")?.to_string());
        if let Release::Popular(pin) = self.release {
            pin.check_host()?;
            if let Some(tag) = &pin.bottle_tag {
                ruby.env("IRNBRU_BOTTLE_TAG", tag);
            }
            if let Some(members) = &pin.archive_members {
                ruby.env("IRNBRU_ARCHIVE_MEMBERS", serde_json::to_string(members)?);
            }
        }
        // Keep the private tree alive until Ruby exits. Real require_relative and
        // __FILE__ retain their upstream semantics inside the read-only sandbox.
        let _inputs = if matches!(self.release, Release::AwsSelectorTar) {
            let tree = tempfile::tempdir()?;
            let root = tree.path().canonicalize()?;
            let formula = format!("Formula/{}.rb", self.name);
            for &(path, contents) in SELECTOR_INPUTS
                .iter()
                .chain(std::iter::once(&(formula.as_str(), self.source)))
            {
                let target = root.join(path);
                fs::create_dir_all(target.parent().unwrap())?;
                fs::write(target, contents)?;
            }
            ruby.arg("-D")
                .arg(format!("TAP_ROOT={}", root.display()))
                .args([
                    "-p",
                    concat!(include_str!("resolve.sb"), include_str!("tap-inputs.sb")),
                ])
                .env("IRNBRU_FORMULA_PATH", root.join(formula));
            Some(tree)
        } else {
            ruby.args(["-p", include_str!("resolve.sb")]);
            None
        };
        let mut child = ruby
            .arg(&runtime.binary)
            .arg("--disable=gems,rubyopt")
            .arg("-I").arg(&runtime.library)
            .arg("-I").arg(&runtime.arch_library)
            .args([
                "-e",
                include_str!("resolve.rb"),
                self.store,
            ])
            .current_dir("/")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        child
            .stdin
            .take()
            .ok_or("missing Ruby input")?
            .write_all(self.source.as_bytes())?;
        let out = child.wait_with_output()?;
        if !out.status.success() {
            return Err(format!(
                "{} formula evaluation failed: {}",
                self.qualified,
                String::from_utf8_lossy(&out.stderr)
            )
            .into());
        }
        let mut model: Value = serde_json::from_slice(&out.stdout)?;
        model["commit"] = self.revision.into();
        model["formula_sha256"] = {
            use sha2::{Digest, Sha256};
            hex(&Sha256::digest(self.source.as_bytes()))
        }
        .into();
        if matches!(self.release, Release::AwsSelectorTar) {
            use sha2::{Digest, Sha256};
            for &(path, contents) in SELECTOR_INPUTS {
                model["tap_input_sha256"][path] = hex(&Sha256::digest(contents.as_bytes())).into();
            }
        }
        let _ = self.model.set(model);
        Ok(self.model.get().unwrap())
    }

    pub fn package(&'static self) -> std::result::Result<Package, String> {
        let name = self.name;
        let model = self.resolve().map_err(|e| e.to_string())?;
        let version = model["version"].as_str().ok_or("missing tap version")?;
        let (url, conflicts) = match self.release {
            Release::Popular(pin) => return pin.package(self, model),
            Release::HashiCorpZip => (
                format!(
                    "https://releases.hashicorp.com/{name}/{version}/{name}_{version}_darwin_arm64.zip"
                ),
                json!([name]),
            ),
            Release::MongoToolsZip => (
                format!(
                    "https://fastdl.mongodb.org/tools/db/mongodb-database-tools-macos-arm64-{version}.zip"
                ),
                json!([]),
            ),
            Release::ReviewedTar | Release::ReviewedZip => {
                let spec = completion::pin(self.store).ok_or("missing completion enrollment")?;
                spec.validate(name, model)?;
                (spec.url.clone(), json!([]))
            }
            Release::OpenAIToolsTar if name == "softnet" => (
                format!(
                    "https://github.com/openai/{name}/releases/download/{version}/{name}.tar.gz"
                ),
                json!([]),
            ),
            Release::OpenAIToolsTar => (
                format!(
                    "https://github.com/openai/{name}/releases/download/v{version}/{name}-darwin-all.tar.gz"
                ),
                json!([]),
            ),
            Release::AwsSelectorTar => (
                format!(
                    "https://github.com/aws/amazon-ec2-instance-selector/releases/download/v{version}/{name}-darwin-arm64.tar.gz"
                ),
                json!([]),
            ),
            Release::AwsRunnerTar => (
                format!(
                    "https://github.com/aws/codecatalyst-runner-cli/releases/download/{version}/ccr_Darwin_arm64.tar.gz"
                ),
                json!([]),
            ),
        };
        let sha = model["sha256"].as_str().ok_or("missing tap checksum")?;
        // The signed app and worker deploy on macOS 27+. Accept the OS requirements
        // reviewed for each pinned formula.
        let expected_requirements = if self.qualified == "openai/tools/softnet" {
            json!(["macos", "macos >= tahoe"])
        } else if name == "tart" {
            json!(["macos", "macos >= ventura"])
        } else {
            Value::Null
        };
        if !version
            .split('.')
            .all(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()))
            || model["url"] != url
            || sha.len() != 64
            || !sha.bytes().all(|b| b.is_ascii_hexdigit())
            || model["requirements"] != expected_requirements
            || model.get("caveats").is_some_and(|v| {
                !v.as_str().is_some_and(|s| {
                    !s.trim().is_empty()
                        && s.trim().len() <= 2048
                        && !s
                            .trim()
                            .lines()
                            .any(|line| line.chars().any(char::is_control))
                })
            })
            || model["dependencies"]
                != if name == "tart" {
                    json!(["openai/tools/softnet"])
                } else {
                    json!([])
                }
            || model["conflicts"] != conflicts
        {
            return Err("unsupported tap release requirements".into());
        }
        let formula =
            serde_json::from_value(json!({"name":self.store,"versions":{"stable":version},
        "dependencies":if name == "tart" {vec!["tap.openai.softnet"]} else {vec![]},"bottle":{"stable":{"files":{}}}}))
            .map_err(|e| e.to_string())?;
        Ok(Package {
            formula,
            metadata: model.clone(),
            source: PackageSource::TapArchive(zb_core::SelectedBottle {
                url,
                sha256: sha.into(),
                tag: format!("tap-{}", self.revision),
                cellar: None,
            }),
        })
    }
}

pub async fn prepare(
    package: &Package,
    staged: &Path,
    commands: &mut completion::Commands,
) -> Result<()> {
    let tap = by_store(&package.formula.name).ok_or("unknown enrolled tap formula")?;
    let archive = package.archive()?;
    let client = reqwest::Client::builder()
        .https_only(true)
        .no_proxy()
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            let url = attempt.url();
            if attempt.previous().len() == 1
                && attempt.previous()[0].host_str() == Some("github.com")
                && url.scheme() == "https"
                && url.port().is_none()
                && url.host_str() == Some("release-assets.githubusercontent.com")
            {
                attempt.follow()
            } else {
                attempt.error("unexpected vendor archive redirect")
            }
        }))
        .timeout(std::time::Duration::from_secs(300))
        .build()?;
    let download_url = match tap.release {
        Release::Popular(pin) => pin.download_url.as_deref().unwrap_or(&archive.url),
        _ => &archive.url,
    };
    let mut response = client.get(download_url).send().await?.error_for_status()?;
    let mut download = tempfile::tempfile_in(staged.parent().ok_or("missing job directory")?)?;
    use sha2::{Digest, Sha256};
    let mut digest = Sha256::new();
    let limit = match tap.release {
        Release::Popular(pin) => pin.size,
        _ => 128 * 1024 * 1024,
    };
    let mut size = 0;
    while let Some(chunk) = response.chunk().await? {
        size += chunk.len() as u64;
        if size > limit {
            return Err("tap download exceeds size limit".into());
        }
        digest.update(&chunk);
        download.write_all(&chunk)?;
    }
    if hex(&digest.finalize()) != archive.sha256 {
        return Err("tap archive checksum mismatch".into());
    }
    download.rewind()?;
    fs::create_dir(staged)?;
    if tap.name == "tart" {
        tart::install_bundle(download, staged)?;
        write_wrapper(staged, tap, tart::BIN)?;
        return commands.generate(tap, staged);
    }
    let name = match tap.release {
        Release::Popular(pin) => return pin.install(download, staged, tap, commands),
        Release::ReviewedZip => {
            let spec = completion::pin(tap.store).ok_or("missing ZIP enrollment")?;
            install_private_zip(download, staged, &spec.libexec_files)?;
            write_wrapper(staged, tap, &format!("libexec/{}", tap.name))?;
            return commands.generate(tap, staged);
        }
        Release::HashiCorpZip
        | Release::AwsSelectorTar
        | Release::OpenAIToolsTar
        | Release::ReviewedTar => tap.name,
        Release::AwsRunnerTar => "ccr",
        Release::MongoToolsZip => {
            if package.metadata["operations"] != json!([{"copy_tree":"*", "to":""}]) {
                return Err("unexpected database tools install operations".into());
            }
            let version = package.metadata["version"]
                .as_str()
                .ok_or("missing tools version")?;
            return install_database_tools(download, staged, version);
        }
    };
    let binary = format!("bin/{name}");
    let completions = [
        format!("etc/bash_completion.d/{name}"),
        format!("share/zsh/site-functions/_{name}"),
        format!("share/fish/vendor_completions.d/{name}.fish"),
    ];

    let mut paths = std::collections::BTreeSet::new();
    let operations = package.metadata["operations"]
        .as_array()
        .ok_or("missing tap install method")?;
    // ReviewedTar has an exact, prevalidated plan: one binary copy followed by the three shell invocations.
    let copies = if matches!(tap.release, Release::ReviewedTar) {
        &operations[..1]
    } else {
        operations
    };
    for op in copies {
        let to = op["to"].as_str().ok_or("invalid install destination")?;
        if !paths.insert(to) {
            return Err("duplicate tap install destination".into());
        }
        match to {
            _ if to == binary && op["copy"] == name => {
                fs::create_dir(staged.join("bin"))?;
                let mut file = fs::File::create_new(staged.join(to))?;
                if matches!(tap.release, Release::HashiCorpZip) {
                    let mut archive = zip::ZipArchive::new(&mut download)?;
                    let member = archive.by_name(name)?;
                    if !member.is_file() {
                        return Err("invalid tap binary".into());
                    }
                    let size = member.size();
                    copy_binary(member, size, &mut file)?;
                } else {
                    let reader = flate2::read::GzDecoder::new(&mut download);
                    let mut archive = tar::Archive::new(reader);
                    let mut found = false;
                    for member in archive.entries()?.raw(true) {
                        let member = member?;
                        let path = member.path_bytes();
                        if !member.header().entry_type().is_file() {
                            return Err("unexpected vendor archive file type".into());
                        }
                        if matches!(tap.release, Release::OpenAIToolsTar | Release::ReviewedTar)
                            && matches!(path.as_ref(), b"LICENSE" | b"README.md")
                            && member.size() <= 1024 * 1024
                        {
                            continue;
                        }
                        if found || path.as_ref() != name.as_bytes() {
                            return Err("unexpected vendor archive member".into());
                        }
                        let size = member.size();
                        copy_binary(member, size, &mut file)?;
                        found = true;
                    }
                    if !found {
                        return Err("missing executable in vendor archive".into());
                    }
                }
                file.set_permissions(fs::Permissions::from_mode(0o755))?;
            }
            _ if completions.iter().any(|path| path == to) => {
                let contents = op["write"]
                    .as_str()
                    .ok_or("unsupported completion operation")?;
                let path = staged.join(to);
                fs::create_dir_all(path.parent().unwrap())?;
                fs::File::create_new(path)?.write_all(contents.as_bytes())?;
            }
            _ => return Err(format!("unsupported tap install operation: {to}").into()),
        }
    }
    if !paths.contains(binary.as_str()) {
        return Err("incomplete tap install method".into());
    }
    if matches!(tap.release, Release::ReviewedTar) {
        commands.generate(tap, staged)?;
    }
    Ok(())
}

fn install_private_zip(
    download: fs::File,
    stage: &Path,
    files: &[completion::PrivateFile],
) -> Result<()> {
    let mut archive = zip::ZipArchive::new(download)?;
    fs::create_dir(stage.join("libexec"))?;
    let mut expected: std::collections::BTreeMap<_, _> = files
        .iter()
        .map(|file| (file.name.as_str(), file.executable))
        .collect();
    let mut total = 0u64;
    for i in 0..archive.len() {
        let member = archive.by_index(i)?;
        let member_name = member.name()?;
        let path = member_name.as_ref();
        // Homebrew copies only the literal names in libexec.install.
        if !files.iter().any(|file| file.name == path) {
            continue;
        }
        let executable = expected
            .remove(path)
            .ok_or("duplicate reviewed ZIP member")?;
        let mode = member.unix_mode().ok_or("missing ZIP mode")?;
        let size = member.size();
        total = total.checked_add(size).ok_or("ZIP size overflow")?;
        if mode & 0o170000 != 0o100000
            || (mode & 0o111 != 0) != executable
            || total > 256 * 1024 * 1024
        {
            return Err("unexpected reviewed ZIP member".into());
        }
        let mut dest = fs::File::create_new(stage.join("libexec").join(path))?;
        copy_binary(member, size, &mut dest)?;
        dest.set_permissions(fs::Permissions::from_mode(if executable {
            0o755
        } else {
            0o644
        }))?;
    }
    if !expected.is_empty() {
        return Err("missing reviewed ZIP member".into());
    }
    Ok(())
}

fn write_wrapper(stage: &Path, tap: &TapFormula, target: &str) -> Result<()> {
    fs::create_dir(stage.join("bin"))?;
    let mut wrapper = fs::File::create_new(stage.join("bin").join(tap.name))?;
    writeln!(
        wrapper,
        "#!/bin/bash\nexec \"/opt/bru/opt/{}/{target}\" \"$@\"",
        tap.store
    )?;
    wrapper.set_permissions(fs::Permissions::from_mode(0o755))?;
    Ok(())
}

// Homebrew stages this ZIP inside its sole wrapper directory. Dir["*"]
// excludes dotfiles at that level, while copying the entire bin directory.
fn install_database_tools(download: fs::File, staged: &Path, version: &str) -> Result<()> {
    let root = format!("mongodb-database-tools-macos-arm64-{version}");
    let wrapper = format!("{root}/");
    let mut expected = std::collections::BTreeMap::new();
    for command in [
        "bsondump",
        "mongodump",
        "mongoexport",
        "mongofiles",
        "mongoimport",
        "mongorestore",
        "mongostat",
        "mongotop",
    ] {
        expected.insert(format!("bin/{command}"), true);
    }
    for name in ["LICENSE.md", "README.md", "THIRD-PARTY-NOTICES"] {
        expected.insert(name.to_owned(), false);
    }
    for suffix in ["sarif", "cdx"] {
        expected.insert(format!("{root}.tgz.{suffix}.json"), false);
    }
    let mut zip = zip::ZipArchive::new(download)?;
    fs::create_dir(staged.join("bin"))?;
    let mut total: u64 = 0;
    for i in 0..zip.len() {
        let member = zip.by_index(i)?;
        let full_name = member.name()?;
        let path = full_name
            .strip_prefix(&wrapper)
            .ok_or("unexpected ZIP wrapper")?;
        if (path.is_empty() || path == "bin/") && member.is_dir() {
            continue;
        }
        if path.starts_with('.') && !path.contains('/') {
            continue;
        }
        let executable = expected
            .remove(path)
            .ok_or("unexpected database tools archive member")?;
        let mode = member.unix_mode().ok_or("missing ZIP file mode")?;
        if mode & 0o170000 != 0o100000 || (mode & 0o111 != 0) != executable {
            return Err("unexpected database tools file type or mode".into());
        }
        let size = member.size();
        total = total.checked_add(size).ok_or("ZIP size overflow")?;
        if total > 512 * 1024 * 1024 {
            return Err("database tools exceed size limit".into());
        }
        let mut file = fs::File::create_new(staged.join(path))?;
        copy_binary(member, size, &mut file)?;
        file.set_permissions(fs::Permissions::from_mode(if executable {
            0o755
        } else {
            0o644
        }))?;
    }
    if !expected.is_empty() {
        return Err("incomplete database tools archive".into());
    }
    Ok(())
}

fn copy_binary(member: impl Read, size: u64, file: &mut fs::File) -> Result<()> {
    if size == 0 || size > 512 * 1024 * 1024 {
        return Err("invalid tap binary size".into());
    }
    if std::io::copy(&mut member.take(size + 1), file)? != size {
        return Err("tap binary size mismatch".into());
    }
    Ok(())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
