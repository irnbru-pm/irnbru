use super::{Identity, Result, hash, manifest};
use crate::go::{COMPILER, PACKAGE_INDEX, store_name, versioned_package};
use serde::Deserialize;
use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
};

#[derive(Deserialize)]
pub(super) struct Request {
    spec: String,
}

pub(super) fn prepare(request: Request, names: &[String], output: &Path) -> Result<()> {
    let package = versioned_package(&request.spec).ok_or("invalid Go package request")?;
    let name = store_name(package);
    if names != [name.as_str()] {
        return Err("Go request identity mismatch".into());
    }
    let work = output.parent().ok_or("missing Go workspace")?;
    let tree = work.join("distribution");
    fs::create_dir(&tree)?;
    let bin = tree.join("bin");
    fs::create_dir(&bin)?;

    let compiler = Path::new(COMPILER).canonicalize()?;
    let go = || {
        let mut command = Command::new(&compiler);
        command
            .env_clear()
            .env("HOME", work)
            .env("TMPDIR", work)
            .env("GOENV", "off")
            .env("GOTOOLCHAIN", "local")
            .env("CGO_ENABLED", "0")
            .env("GOWORK", "off")
            .env("GOBIN", &bin)
            .env("GOPATH", work.join("gopath"))
            .env("GOCACHE", work.join("cache"))
            .env("GOVCS", "*:off")
            .env("GOPROXY", "https://proxy.golang.org")
            .env("GOSUMDB", "sum.golang.org")
            .env("SSL_CERT_FILE", "/opt/bru/etc/ca-certificates/cert.pem")
            .current_dir(work)
            .stdin(Stdio::null());
        command
    };
    let status = go()
        .args(["install", "-trimpath", &request.spec])
        .status()?;
    if !status.success() {
        return Err("Go could not build the requested package with Bru's installed toolchain and cgo disabled".into());
    }

    let commands = fs::read_dir(&bin)?.collect::<std::io::Result<Vec<_>>>()?;
    let [command] = commands.as_slice() else {
        return Err("Go did not produce exactly one command".into());
    };
    if !command.file_type()?.is_file() {
        return Err("invalid Go executable".into());
    }
    let build_info = go()
        .args(["version", "-m"])
        .arg(command.path().strip_prefix(work)?)
        .output()?;
    if !build_info.status.success() {
        return Err("could not read Go build metadata".into());
    }
    let metadata = std::str::from_utf8(&build_info.stdout)?;
    let version = module_version(metadata, package)?;

    let mut prepared = manifest(&tree, "{}")?;
    let digest = hash(&serde_json::to_vec(&prepared.entries)?);
    prepared.identity = serde_json::to_string(&Identity {
        recipe: "go-tool-v1".into(), name: name.clone(), version: version.into(),
        bottle_url: format!("{PACKAGE_INDEX}{package}"), bottle_tag: "go".into(),
        bottle_digest: digest.clone(), version_scheme: None, metadata_digest: hash(metadata.as_bytes()),
        preparation_digest: Some(digest), dependencies: vec![],
        preparation_notices: vec!["Built with Bru’s installed Go toolchain, the public Go module proxy and checksum database, and cgo disabled.".into()],
        formula_review: None, service: None, tap_metadata: None, tap_conflicts: vec![], cask_binaries: None,
        keg_only: false, postgresql_links: None,
    })?;
    let generation = hash(prepared.identity.as_bytes());
    let rack = output.join("pkg").join(&name);
    fs::create_dir_all(&rack)?;
    fs::rename(tree, rack.join(&generation))?;
    fs::write(
        rack.join(format!("{generation}.json")),
        serde_json::to_vec(&prepared)?,
    )?;
    fs::write(
        output.join("plan.json"),
        serde_json::to_vec(&serde_json::json!({
            "format":1, "requested":names, "generations":{name:generation}
        }))?,
    )?;
    Ok(())
}

fn module_version<'a>(metadata: &'a str, package: &str) -> Result<&'a str> {
    if !metadata
        .lines()
        .any(|line| line.strip_prefix("\tpath\t") == Some(package))
    {
        return Err("Go built a different command".into());
    }
    let (module, version) = metadata
        .lines()
        .find_map(|line| {
            let mut fields = line.strip_prefix("\tmod\t")?.split('\t');
            Some((fields.next()?, fields.next()?))
        })
        .ok_or("missing Go module version")?;
    if (module == package
        || package
            .strip_prefix(module)
            .is_some_and(|tail| tail.starts_with('/')))
        && version.starts_with('v')
        && crate::catalog::component(version).is_ok()
    {
        return Ok(version);
    }
    Err("invalid Go module identity".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_module_version_for_the_requested_command() {
        let info = "tool: go1.27.4\n\tpath\texample.com/mod/cmd/tool\n\tmod\texample.com/mod\tv1.2.3\th1:checksum\n";
        assert_eq!(
            module_version(info, "example.com/mod/cmd/tool").unwrap(),
            "v1.2.3"
        );
        assert!(module_version(info, "example.com/mod/cmd/other").is_err());
    }
}
