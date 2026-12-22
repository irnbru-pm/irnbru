// A compiler or build script runs in a separate process and can write only to
// private scratch space. Ruby copies its output back with the install sandbox.
use super::build_dependencies::Closure;
use crate::Result;
use serde::{Deserialize, Serialize};
use std::os::fd::AsFd;
use std::{
    ffi::CString,
    fs,
    io::{BufRead, Read, Write},
    path::Path,
    process::{Command, Stdio},
};

#[derive(Deserialize, Serialize)]
pub(super) struct Request {
    pub argv: Vec<String>,
    pub cwd: String,
    pub env: std::collections::BTreeMap<String, String>,
}

pub fn child(args: &[String]) -> Result<()> {
    let [job, output, cmake_provider] = args else {
        return Err("invalid formula build workspace".into());
    };
    let job = Path::new(job);
    let output = Path::new(output);
    if unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() }
        || job.canonicalize()? != job
        || job.parent() != output.parent()
    {
        return Err("invalid formula build identity or workspace".into());
    }
    let mut input = std::io::stdin().lock();
    let read_line = |input: &mut std::io::StdinLock| -> Result<String> {
        let mut line = String::new();
        input.take(65537).read_line(&mut line)?;
        if line.len() > 65536 {
            return Err("oversized formula build message".into());
        }
        Ok(line)
    };
    let deps: Closure = serde_json::from_str(&read_line(&mut input)?)?;
    deps.validate(output)?;
    let work = job.join("build-work");
    let tree = work.join("tree");
    let source = job.join("archive");
    let proxy = job.join("go-proxy");
    let keg = job.join("keg");
    let prefix = work.join("prefix");
    let git_inputs = job.join("git-inputs");
    let config = git_inputs.join("xcode.json");
    let mut mirrors = Vec::<String>::new();
    let mut developer = Path::new("/Library/Developer/CommandLineTools").to_owned();
    if config.exists() {
        mirrors = serde_json::from_reader(fs::File::open(config)?)?;
        let selection = Command::new("/usr/bin/xcode-select")
            .arg("-p")
            .env_clear()
            .output()?;
        developer = Path::new(std::str::from_utf8(&selection.stdout)?.trim()).canonicalize()?;
        if !selection.status.success()
            || !developer.starts_with("/Applications")
            || !developer.ends_with("Contents/Developer")
        {
            return Err("expected selected Xcode under /Applications".into());
        }
    }
    let mut profile = String::from(
        r#"(version 1)
(deny default)
(allow sysctl-read file-read-metadata process-fork)
(allow file-read* (subpath "/Library/Developer/CommandLineTools"))
(allow file-map-executable (subpath "/Library/Developer/CommandLineTools/usr"))
(allow process-exec (subpath "/Library/Developer/CommandLineTools/usr/bin") (subpath "/Library/Developer/CommandLineTools/usr/libexec"))
(allow file-read* file-map-executable (subpath "/System") (subpath "/usr/lib") (subpath "/usr/bin") (subpath "/bin"))
(allow process-exec (subpath "/usr/bin") (subpath "/bin"))
(allow file-read* (literal "/") (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random"))
; CPython loads the system MIME database when pip opens a local wheel.
(allow file-read-data (literal "/private/etc/apache2/mime.types"))
(allow file-write-data (literal "/dev/null"))
(deny network-outbound (remote ip) (with send-signal SIGKILL))
(deny file-write-setugid)
"#,
    );
    profile.push_str(&format!(
        "(allow file-read* (literal {}))\n",
        serde_json::to_string(cmake_provider)?
    ));
    for (operations, dir) in [
        ("file-read*", &source),
        ("file-read*", &job.join("gopath")),
        ("file-read*", &keg),
        ("file-read*", &proxy),
        (
            "file-read* file-write* file-map-executable process-exec",
            &work,
        ),
    ] {
        profile.push_str(&format!(
            "(allow {operations} (subpath {}))\n",
            serde_json::to_string(dir)?
        ));
    }
    for dir in deps.0.values() {
        profile.push_str(&format!(
            "(allow file-read* file-map-executable process-exec (subpath {}))\n",
            serde_json::to_string(dir)?
        ));
    }
    if developer.ends_with("Contents/Developer") {
        let contents = developer.parent().unwrap();
        profile.push_str(&format!(
            "(allow file-read* file-map-executable (subpath {}))\n",
            serde_json::to_string(contents)?
        ));
        profile.push_str(&format!(
            "(allow process-exec (subpath {}) (subpath {}))\n",
            serde_json::to_string(&developer.join("Toolchains"))?,
            serde_json::to_string(&developer.join("usr"))?
        ));
        profile.push_str(&format!(
            "(allow file-read* (subpath {}))\n",
            serde_json::to_string(&git_inputs)?
        ));
    }
    let libs = deps.library_dirs()?;
    crate::preparation_sandbox::apply(&CString::new(profile)?)?;
    // Use SwiftPM's native build engine so link jobs run in the offline sandbox.
    let swift_tools = work.join("swift-tools");
    if developer.ends_with("Contents/Developer") {
        use std::os::unix::fs::PermissionsExt;
        fs::create_dir(&swift_tools)?;
        let wrapper = swift_tools.join("swift");
        fs::write(
            &wrapper,
            r#"#!/bin/sh
if [ "$1" = build ]; then
    shift
    exec "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" build --build-system native -Xswiftc -F -Xswiftc "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/Library/Frameworks" -Xswiftc -I -Xswiftc "$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer/usr/lib" "$@"
fi
exec "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" "$@"
"#,
        )?;
        fs::set_permissions(wrapper, fs::Permissions::from_mode(0o755))?;
    }
    loop {
        let line = read_line(&mut input)?;
        if line.is_empty() {
            return Ok(());
        }
        let request: Request = serde_json::from_str(&line)?;
        let cwd = if request.cwd == "." {
            tree.clone()
        } else {
            if !crate::preparation::safe_path(&request.cwd) {
                return Err("invalid source build directory".into());
            }
            tree.join(request.cwd)
        };
        // Copy inside Seatbelt. Source and result never share writable inodes.
        for (from, to) in [(&source, &tree), (&keg, &prefix)] {
            if fs::symlink_metadata(to).is_ok() {
                fs::remove_dir_all(to)?;
            }
            let status = Command::new("/bin/cp")
                .args(["-R", "-P"])
                .arg(from)
                .arg(to)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .status()?;
            if !status.success() {
                return Err("cannot snapshot build inputs".into());
            }
        }
        let (tool, args) = request.argv.split_first().ok_or("empty build command")?;
        let mut dirs: Vec<_> = deps.0.values().map(|p| p.join("bin")).collect();
        if developer.ends_with("Contents/Developer") {
            dirs.push(swift_tools.clone());
            dirs.push(developer.join("Toolchains/XcodeDefault.xctoolchain/usr/bin"));
            dirs.push(developer.join("usr/bin"));
        }
        dirs.extend([
            Path::new("/usr/bin").to_owned(),
            Path::new("/bin").to_owned(),
        ]);
        let requested = Path::new(tool);
        let exe = if let Ok(rel) = requested.strip_prefix("/opt/bru/opt") {
            let parts: Vec<_> = rel.components().map(|part| part.as_os_str()).collect();
            if parts.len() != 3
                || parts[1] != "bin"
                || !crate::preparation::safe_path(rel.to_str().unwrap_or(""))
            {
                return Err("invalid dependency executable".into());
            }
            let dir = deps
                .0
                .get(parts[0].to_str().unwrap_or(""))
                .ok_or("missing declared tool")?;
            let executable = dir.join("bin").join(parts[2]).canonicalize()?;
            if !executable.starts_with(dir) {
                return Err("dependency executable escapes its keg".into());
            }
            executable
        } else if let Ok(rel) = requested.strip_prefix(&keg) {
            if !crate::preparation::safe_path(rel.to_str().unwrap_or("")) {
                return Err("invalid staged executable".into());
            }
            prefix.join(rel)
        } else {
            if tool.contains('/') || tool.is_empty() {
                return Err("expected a declared build tool".into());
            }
            dirs.iter()
                .map(|p| p.join(tool))
                .find(|p| p.is_file())
                .ok_or("missing declared build tool")?
        };
        let mut command = Command::new(exe);
        command
            .env_clear()
            .env("CMAKE_PREFIX_PATH", std::env::join_paths(deps.0.values())?)
            .env("DEVELOPER_DIR", &developer)
            .env("HOME", &work)
            .env("TMPDIR", &work)
            .env("PATH", std::env::join_paths(dirs)?)
            .env("DYLD_LIBRARY_PATH", std::env::join_paths(&libs)?)
            .env(
                "DYLD_FRAMEWORK_PATH",
                std::env::join_paths(deps.0.values().map(|p| p.join("Frameworks")))?,
            );
        if developer.ends_with("Contents/Developer") {
            command
                .env(
                    "SDKROOT",
                    developer.join("Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"),
                )
                .env("LLVM_CAS_MAX_MAPPING_SIZE", "268435456")
                .env("CLANG_MODULE_CACHE_PATH", work.join("clang-cache"))
                .env("SWIFTPM_MODULECACHE_OVERRIDE", work.join("swift-cache"))
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .env("GIT_ALLOW_PROTOCOL", "file");
            let text_links = git_inputs.join("text-symlinks").is_file();
            command.env("GIT_CONFIG_COUNT", (mirrors.len() + usize::from(text_links)).to_string());
            if text_links {
                command.env("GIT_CONFIG_KEY_0", "core.symlinks").env("GIT_CONFIG_VALUE_0", "false");
            }
            for (index, url) in mirrors.iter().enumerate() {
                let local = reqwest::Url::from_directory_path(git_inputs.join(index.to_string()))
                    .map_err(|_| "invalid SwiftPM mirror path")?;
                let index = index + usize::from(text_links);
                command
                    .env(
                        format!("GIT_CONFIG_KEY_{index}"),
                        format!("url.{local}.insteadOf"),
                    )
                    .env(format!("GIT_CONFIG_VALUE_{index}"), url);
            }
        }
        if let Some(go) = deps.0.get("go") {
            let module_mode = if super::gomod::module_root(&tree, &cwd).is_some_and(|p| p.join("vendor/modules.txt").is_file()) { "vendor" } else { "readonly" };
            command
                .env("GOROOT", go.join("libexec"))
                .env("GOPATH", work.join("gopath"))
                .env("GOCACHE", work.join("gocache"))
                .env(
                    "GOPROXY",
                    reqwest::Url::from_directory_path(&proxy)
                        .map_err(|_| "invalid Go proxy path")?
                        .as_str(),
                )
                .env("GOSUMDB", "off")
                .env("GOTOOLCHAIN", "local")
                .env("GOENV", "off")
                // The staged source is a snapshot. Its enclosing checkout has
                // no bearing on the version embedded by the formula.
                .env("GOFLAGS", format!("-mod={module_mode} -modcacherw -buildvcs=false"));
        }
        // Preserve formula-supplied build flags and map staging paths to scratch.
        // Tool selection, loader paths and offline module policy belong to the worker.
        let translate = |v: &str| {
            v.replace(keg.to_str().unwrap(), prefix.to_str().unwrap())
                .replace(source.to_str().unwrap(), tree.to_str().unwrap())
        };
        for (key, val) in &request.env {
            if key == "GOPROXY" && val.is_empty() && deps.0.contains_key("go") {
                continue; // An unset formula preference uses the worker's offline proxy.
            }
            if key == "GOPATH" {
                // Legacy Go formulae link their source into a private GOPATH.
                // Reconstruct the link in scratch; never follow Ruby's path into the host.
                let legacy = std::env::join_paths([job.join("gopath"), source.join("Godeps/_workspace")])?;
                if legacy == val.as_str() && tool == "go" && args.first().is_some_and(|arg| arg == "build")
                    && deps.0.contains_key("go") {
                    let import = args.last().filter(|arg| crate::preparation::safe_path(arg)
                        && arg.bytes().all(|b| b.is_ascii_alphanumeric() || b"./_-".contains(&b)))
                        .ok_or("invalid GOPATH import")?;
                    if job.join("gopath/src").join(import).canonicalize()? != source {
                        return Err("unexpected GOPATH source".into());
                    }
                    let scratch = tempfile::tempdir_in(&work)?.keep();
                    let link = scratch.join("src").join(import);
                    fs::create_dir_all(link.parent().unwrap())?;
                    std::os::unix::fs::symlink(&tree, link)?;
                    command.env("GO111MODULE", "off").env("GOFLAGS", "-buildvcs=false")
                        .env("GOPATH", std::env::join_paths([scratch, tree.join("Godeps/_workspace")])?);
                } else if !Path::new(val).starts_with(job) {
                    return Err("GOPATH outside the build job".into());
                }
                continue;
            }
            if [
                "DEVELOPER_DIR",
                "PATH",
                "HOME",
                "TMPDIR",
                "GOPROXY",
                "GOSUMDB",
                "GOTOOLCHAIN",
                "GOENV",
                "GOROOT",
                "GOFLAGS",
            ]
            .contains(&key.as_str())
                || key.starts_with("DYLD_")
                || !key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
            {
                return Err(format!("unsupported build environment override {key}").into());
            }
            command.env(key, translate(val));
        }
        let status = command
            .args(args.iter().map(|a| translate(a)))
            .current_dir(cwd)
            .stdin(Stdio::null())
            .stdout(Stdio::from(std::io::stderr().as_fd().try_clone_to_owned()?))
            .status()?;
        if !status.success() {
            return Err(format!("formula build command {tool} failed ({status})").into());
        }
        std::io::stdout().write_all(b".")?;
        std::io::stdout().flush()?;
    }
}
