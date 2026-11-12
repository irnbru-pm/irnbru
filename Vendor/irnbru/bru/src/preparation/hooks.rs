//! Isolated declarative preparation and reviewed adaptations. Never call the unrestricted run_steps.
use super::{Result, hash};
use std::{collections::BTreeMap, fs, os::unix::fs::PermissionsExt, path::Path};

pub(super) fn validate(name: &str, metadata: &serde_json::Value) -> Result<()> {
    let empty = serde_json::json!([]);
    let steps = metadata.get("post_install_steps").unwrap_or(&empty);
    let fixture = match name {
        "ca-certificates" => Some(include_str!(
            "../../fixtures/preparation/ca-certificates.json"
        )),
        "openssl@4" => Some(include_str!("../../fixtures/preparation/openssl@4.json")),
        "node" => Some(include_str!("../../fixtures/preparation/node.json")),
        "container" => Some(include_str!("../../fixtures/preparation/container.json")),
        _ => None,
    };
    if let Some(fixture) = fixture {
        if *steps != serde_json::from_str::<serde_json::Value>(fixture)? {
            return Err(format!("{name}: installation recipe changed; review required").into());
        }
    } else {
        let steps: Vec<zb_core::PostInstallStep> = serde_json::from_value(steps.clone())?;
        zb_io::installer::post_install::validate_isolated_steps(
            &context(name, "1", Path::new("/unpublished/keg")),
            &steps,
        )
        .map_err(|e| format!("{name}: {e}"))?;
    }
    Ok(())
}

fn context(
    name: &str,
    version: &str,
    root: &Path,
) -> zb_io::installer::post_install::PostInstallContext {
    zb_io::installer::post_install::PostInstallContext {
        prefix: root.into(),
        cellar: root.into(),
        keg: root.into(),
        temp: root.join(".scratch"),
        cache: root.join(".cache"),
        name: name.into(),
        version: version.split('_').next().unwrap().into(),
    }
}

pub(super) fn notices(name: &str, metadata: &serde_json::Value) -> Result<Vec<String>> {
    if name == "container" {
        return Ok(vec!["Manual lifecycle step: stop existing container services before installing or upgrading, then restart them afterward. IrnBru does not run Homebrew's service-shutdown script. If no container service is running, no action is needed. For a user-managed service, use `container system stop`; services in other users' or system launchd domains must be stopped by their owner. Install the kernel separately with `container system kernel set --recommended` before running containers.".into()]);
    }
    let steps: Vec<zb_core::PostInstallStep> = serde_json::from_value(
        metadata
            .get("post_install_steps")
            .cloned()
            .unwrap_or(serde_json::json!([])),
    )?;
    let notices: Vec<String> = steps
        .into_iter()
        .filter_map(|s| {
            if let zb_core::StepAction::Warn { message } = s.action {
                Some(message.split_whitespace().collect::<Vec<_>>().join(" "))
            } else {
                None
            }
        })
        .collect();
    if notices.len() > 32 || notices.iter().any(|n| n.is_empty() || n.len() > 2048 || n.chars().any(|c| c.is_control())) {
        return Err("preparation notices exceed review limits".into());
    }
    Ok(notices)
}

pub(super) fn prepare_files(
    name: &str,
    version: &str,
    root: &Path,
    steps: &[zb_core::PostInstallStep],
) -> Result<()> {
    if name == "container" {
        let script = root.join("libexec/ensure-container-stopped.sh");
        if script.canonicalize()? != script
            || !fs::symlink_metadata(&script)?.is_file()
            || hash(&fs::read(script)?)
                != "fc8c536390e0fc376b17aeb58b802cbcd7a7bbc91556748dc01566f36b4b6b89"
        {
            return Err("container lifecycle script changed; review required".into());
        }
    } else if !["node", "openssl@4", "ca-certificates"].contains(&name) {
        zb_io::installer::post_install::run_isolated_steps(&context(name, version, root), steps)
            .map_err(|e| format!("{name}: {e}"))?;
    }
    Ok(())
}

pub(super) fn prepare_ca(root: &Path, job: &Path) -> Result<String> {
    let context = zb_io::installer::post_install::PostInstallContext {
        prefix: job.into(),
        cellar: job.into(),
        name: "ca-certificates".into(),
        version: String::new(),
        keg: root.into(),
        temp: job.into(),
        cache: job.into(),
    };
    // Reject redirected inputs before the native CA implementation opens them.
    for path in ["libexec/post-install", "share/ca-certificates/cacert.pem"] {
        let file = root.join(path);
        if file.canonicalize()? != file || !fs::symlink_metadata(&file)?.is_file() {
            return Err("redirected CA input".into());
        }
    }
    let bytes = zb_io::installer::post_install::build_reviewed_ca_bundle(&context)
        .map_err(|e| e.to_string())?;
    fs::create_dir(root.join("runtime"))?;
    fs::write(root.join("runtime/cert.pem"), &bytes)?;
    Ok(hash(&bytes))
}

pub(super) fn adapt(
    name: &str,
    root: &Path,
    output: &Path,
    generations: &BTreeMap<String, String>,
) -> Result<()> {
    if name == "uvwasi" {
        let path = root.join("lib/pkgconfig/uvwasi.pc");
        let text = fs::read_to_string(&path)?;
        let dependency = format!(
            "/opt/bru/pkg/libuv/{}",
            generations.get("libuv").ok_or("missing libuv dependency")?
        );
        if !text.contains("libuv_includedir=/opt/bru/include\n")
            || !text.contains("-l/opt/bru/lib/libuv.dylib")
        {
            return Err("uvwasi pkg-config recipe changed; review required".into());
        }
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644))?;
        fs::write(
            path,
            text.replace(
                "libuv_includedir=/opt/bru/include\n",
                &format!("libuv_includedir={dependency}/include\n"),
            )
            .replace(
                "-l/opt/bru/lib/libuv.dylib",
                &format!("{dependency}/lib/libuv.dylib"),
            ),
        )?;
        let cmake = root.join("lib/cmake/uvwasi/uvwasiTargets.cmake");
        let text = fs::read_to_string(&cmake)?;
        if !text.contains("INTERFACE_LINK_LIBRARIES \"/opt/bru/lib/libuv.dylib\"") {
            return Err("uvwasi CMake recipe changed; review required".into());
        }
        fs::set_permissions(&cmake, fs::Permissions::from_mode(0o644))?;
        fs::write(
            cmake,
            text.replace(
                "\"/opt/bru/lib/libuv.dylib\"",
                &format!("\"{dependency}/lib/libuv.dylib\""),
            ),
        )?;
        return Ok(());
    }
    if !["node", "openssl@4"].contains(&name) {
        return Ok(());
    }
    let generation = generations
        .get("ca-certificates")
        .ok_or("missing CA dependency")?;
    let bundle = output
        .join("pkg/ca-certificates")
        .join(generation)
        .join("runtime/cert.pem");
    fs::create_dir(root.join("runtime"))?;
    fs::copy(bundle, root.join("runtime/cert.pem"))?;
    let binary = if name == "node" { "node" } else { "openssl" };
    let source = root.join("bin").join(binary);
    if source.canonicalize()? != source || !fs::symlink_metadata(&source)?.is_file() {
        return Err("redirected runtime executable".into());
    }
    fs::create_dir(root.join("runtime/bin"))?;
    // Preserve @executable_path/../lib after moving the executable behind its launcher.
    // This stays within the immutable generation; no shared library search path is added.
    std::os::unix::fs::symlink("../lib", root.join("runtime/lib"))?;
    fs::rename(&source, root.join("runtime/bin").join(binary))?;
    let installed = format!("/opt/bru/pkg/{name}/{}", generations[name]);
    let modules = format!(
        "/opt/bru/pkg/openssl@4/{}/lib/ossl-modules",
        generations
            .get("openssl@4")
            .ok_or("missing OpenSSL dependency")?
    );
    // OpenSSL's fixed-size compiled default cannot grow to a generation path.
    // Set its supported override in the public launcher, preserving explicit user overrides.
    fs::write(
        &source,
        format!(
            "#!/bin/sh\nif [ -z \"${{SSL_CERT_FILE+x}}\" ]; then\n  export SSL_CERT_FILE='{installed}/runtime/cert.pem'\nfi\nif [ -z \"${{OPENSSL_MODULES+x}}\" ]; then\n  export OPENSSL_MODULES='{modules}'\nfi\nexec '{installed}/runtime/bin/{binary}' \"$@\"\n"
        ),
    )?;
    fs::set_permissions(source, fs::Permissions::from_mode(0o755))?;
    if name == "node" {
        // Keep npm's existing keg-local npm/npx links. Its global prefix remains
        // protected; project installs do not need to mutate the Node generation.
        for (command, script) in [("npm", "npm-cli.js"), ("npx", "npx-cli.js")] {
            let link = root.join("bin").join(command);
            let target = format!("../libexec/lib/node_modules/npm/bin/{script}");
            if !fs::symlink_metadata(&link)?.is_symlink() {
                return Err("unexpected npm command".into());
            }
            fs::remove_file(&link)?;
            std::os::unix::fs::symlink(target, link)?;
        }
        for section in ["man1", "man5", "man7"] {
            let source = root.join("libexec/lib/node_modules/npm/man").join(section);
            let destination = root.join("share/man").join(section);
            fs::create_dir_all(&destination)?;
            for entry in fs::read_dir(source)? {
                let entry = entry?;
                let file = entry.file_name();
                let name = file.to_str().ok_or("invalid npm manual name")?;
                if ["npm", "npx", "package-"]
                    .iter()
                    .any(|prefix| name.starts_with(prefix))
                {
                    let path = destination.join(&file);
                    if fs::symlink_metadata(&path).is_ok() {
                        return Err("conflicting npm manual".into());
                    }
                    std::os::unix::fs::symlink(
                        format!("../../../libexec/lib/node_modules/npm/man/{section}/{name}"),
                        path,
                    )?;
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_exact_reviewed_steps_are_accepted() {
        let steps: serde_json::Value =
            serde_json::from_str(include_str!("../../fixtures/preparation/node.json")).unwrap();
        assert!(validate("node", &serde_json::json!({"post_install_steps": steps})).is_ok());
        assert!(validate("node", &serde_json::json!({"post_install_steps": []})).is_err());
        assert!(validate("evil", &serde_json::json!({"post_install_steps": steps})).is_err());
        let mut changed = steps;
        changed[0]["path"]["path"] = "/etc".into();
        assert!(validate("node", &serde_json::json!({"post_install_steps": changed})).is_err());
        assert!(validate("jq", &serde_json::json!({})).is_ok());
    }

    #[test]
    fn generic_file_steps_are_not_formula_allowlisted_and_run_stays_blocked() {
        let files=serde_json::json!({"post_install_steps":[{"type":"mkdir_p","path":{"base":"var","path":"data"}}]});
        for name in ["example", "another-formula"] { assert!(validate(name,&files).is_ok()); }
        let run=serde_json::json!({"post_install_steps":[{"type":"run","command":{"path":"/bin/true"}}]});
        assert!(validate("example",&run).unwrap_err().to_string().contains("step 1"));
        let fixture: serde_json::Value=serde_json::from_str(include_str!("../../fixtures/preparation/container.json")).unwrap();
        assert!(validate("container",&serde_json::json!({"post_install_steps":fixture})).is_ok());
        assert!(validate("container",&run).is_err());
        let root=tempfile::tempdir().unwrap(); fs::create_dir(root.path().join("libexec")).unwrap();
        fs::write(root.path().join("libexec/ensure-container-stopped.sh"),"changed").unwrap();
        assert!(prepare_files("container","1",root.path(),&[]).is_err());
        assert!(notices("container",&serde_json::json!({})).unwrap()[0].contains("Manual lifecycle"));
    }

    #[test]
    fn unknown_ca_script_is_never_executed() {
        let job = tempfile::tempdir().unwrap();
        let root = job.path().canonicalize().unwrap().join("ca");
        fs::create_dir_all(root.join("libexec")).unwrap();
        fs::create_dir_all(root.join("share/ca-certificates")).unwrap();
        fs::write(root.join("libexec/post-install"), "#!/bin/sh\nexit 0\n").unwrap();
        fs::write(root.join("share/ca-certificates/cacert.pem"), "invalid").unwrap();
        assert!(
            prepare_ca(&root, job.path())
                .unwrap_err()
                .to_string()
                .contains("review required")
        );
        assert!(!root.join("runtime").exists());
    }

    #[test]
    fn launchers_pin_runtime_assets_and_preserve_explicit_tls_settings() {
        let job = tempfile::tempdir().unwrap();
        let root = job.path().canonicalize().unwrap().join("openssl");
        fs::create_dir_all(root.join("bin")).unwrap();
        fs::create_dir_all(root.join("lib")).unwrap();
        fs::write(root.join("lib/library.dylib"), "library").unwrap();
        fs::write(root.join("bin/openssl"), "original executable").unwrap();
        let ca = job.path().join("pkg/ca-certificates/ca/runtime");
        fs::create_dir_all(&ca).unwrap();
        fs::write(ca.join("cert.pem"), "trusted certs").unwrap();
        let generations = BTreeMap::from([
            ("ca-certificates".into(), "ca".into()),
            ("openssl@4".into(), "ssl".into()),
        ]);
        adapt("openssl@4", &root, job.path(), &generations).unwrap();
        assert_eq!(
            fs::read_to_string(root.join("runtime/bin/openssl")).unwrap(),
            "original executable"
        );
        assert_eq!(
            fs::read_to_string(root.join("runtime/cert.pem")).unwrap(),
            "trusted certs"
        );
        assert_eq!(
            fs::read(root.join("runtime/bin/../lib/library.dylib")).unwrap(),
            b"library"
        );
        let launcher = fs::read_to_string(root.join("bin/openssl")).unwrap();
        assert!(launcher.contains("/opt/bru/pkg/openssl@4/ssl/runtime/cert.pem"));
        assert!(launcher.contains("${SSL_CERT_FILE+x}"));
        assert!(launcher.contains("${OPENSSL_MODULES+x}"));
        assert!(launcher.ends_with("\"$@\"\n"));
        assert!(!job.path().join("etc").exists());
    }
}
