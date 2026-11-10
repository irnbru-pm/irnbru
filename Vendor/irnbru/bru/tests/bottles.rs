//! Opt-in real bottle smoke test. Never uses setuid or modifies /opt.
mod support;
#[tokio::test]
#[ignore = "downloads official bottles; run explicitly with --ignored --nocapture"]
async fn installs_and_runs_jq_then_uninstalls() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().canonicalize().unwrap();
    for dir in ["pkg", "tmp", "bin", "libexec"] {
        std::fs::create_dir_all(prefix.join(dir)).unwrap();
    }
    std::fs::copy(
        env!("CARGO_BIN_EXE_bru-worker"),
        prefix.join("libexec/bru-worker"),
    )
    .unwrap();
    let mut manager = bru::manager::Manager::open(&prefix).unwrap();
    let packages = bru::catalog::Catalog::new()
        .unwrap()
        .resolve(&["jq".into()])
        .await
        .unwrap();
    manager
        .install(packages, false, &Default::default(), &[])
        .await
        .unwrap();
    assert!(!prefix.join("var/cache/bru/blobs").exists());
    let output = std::process::Command::new(prefix.join("bin/jq"))
        .args(["-n", "2+2"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(output.stdout, b"4\n");
    assert!(manager.uninstall("oniguruma", &Default::default()).is_err());
    manager.uninstall("jq", &Default::default()).unwrap();
    assert!(!prefix.join("bin/jq").exists());
}

#[tokio::test]
async fn failed_hook_keeps_previous_installation_active() {
    use sha2::{Digest, Sha256};
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().canonicalize().unwrap();
    for dir in ["pkg", "tmp", "bin", "libexec", "etc", "fixtures"] {
        std::fs::create_dir_all(prefix.join(dir)).unwrap();
    }
    std::fs::copy(
        env!("CARGO_BIN_EXE_bru-worker"),
        prefix.join("libexec/bru-worker"),
    )
    .unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let mut manager = bru::manager::Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    for version in ["1", "2"] {
        let source = tempfile::tempdir().unwrap();
        let bin = source.path().join(format!("fixture/{version}/bin"));
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("fixture"), version).unwrap();
        let archive = source.path().join("bottle.tar.gz");
        assert!(
            std::process::Command::new("/usr/bin/tar")
                .arg("-czf")
                .arg(&archive)
                .arg("-C")
                .arg(source.path())
                .arg("fixture")
                .status()
                .unwrap()
                .success()
        );
        let digest = Sha256::digest(std::fs::read(&archive).unwrap())
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        std::fs::copy(&archive, prefix.join(format!("fixtures/{digest}"))).unwrap();
        let steps = if version == "1" {
            serde_json::json!([
                {"type":"mkdir_p", "path":{"base":"prefix", "path":"allowed"}},
                {"type":"mkdir_p", "path":{"base":"homebrew_prefix", "path":"etc/core-output"}}
            ])
        } else {
            serde_json::json!([
                {"type":"mkdir_p", "path":{"base":"prefix", "path":"allowed"}},
                {"type":"mkdir_p", "path":{"base":"homebrew_prefix", "path":"forbidden"}}
            ])
        };
        let metadata = serde_json::json!({"name":"fixture", "tap":"homebrew/core", "dependencies":[], "versions":{"stable":version},
            "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation", "sha256":digest,
                "url":format!("https://ghcr.io/v2/homebrew/core/fixture/blobs/sha256:{digest}")}}}}, "post_install_steps":steps });
        let package = bru::catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
        if version == "1" {
            std::fs::write(prefix.join("bin/fixture"), "existing command").unwrap();
            manager
                .install_for_exec(vec![package.clone()])
                .await
                .unwrap();
            assert!(!manager.state["fixture"].linked);
            assert!(prefix.join("opt/fixture").is_symlink());
            assert_eq!(
                std::fs::read_to_string(prefix.join("bin/fixture")).unwrap(),
                "existing command"
            );
            assert!(
                manager
                    .install(vec![package.clone()], false, &Default::default(), &[])
                    .await
                    .is_err()
            );
            assert!(!manager.state["fixture"].linked);
            std::fs::remove_file(prefix.join("bin/fixture")).unwrap();
            manager
                .install(vec![package.clone()], false, &Default::default(), &[])
                .await
                .unwrap();
            assert!(manager.state["fixture"].linked);
            assert!(prefix.join("bin/fixture").is_symlink());
            // Exec must not unpublish an already activated package.
            manager
                .install_for_exec(vec![package.clone()])
                .await
                .unwrap();
            assert!(prefix.join("bin/fixture").is_symlink());
        }
        let result = manager
            .install(vec![package], true, &Default::default(), &[])
            .await;
        if version == "1" {
            result.unwrap();
        } else {
            let error = result.unwrap_err().to_string();
            assert!(error.contains("post-install failed"), "{error}");
        }
    }
    assert_eq!(manager.state["fixture"].version, "1");
    assert!(prefix.join("pkg/fixture/1/allowed").is_dir());
    assert!(prefix.join("etc/core-output").is_dir());
    assert_eq!(
        std::fs::read_to_string(prefix.join("bin/fixture")).unwrap(),
        "1"
    );
    assert!(!prefix.join("forbidden").exists());
    assert!(!prefix.join("pkg/fixture/2").exists());
}

#[tokio::test]
#[ignore = "downloads the official CA bottle; run explicitly with --ignored --nocapture"]
async fn installs_ca_bundle_inside_its_keg() {
    let root = tempfile::tempdir().unwrap();
    let prefix = root.path().canonicalize().unwrap();
    for dir in ["pkg", "tmp", "bin", "libexec", "etc"] {
        std::fs::create_dir_all(prefix.join(dir)).unwrap();
    }
    std::fs::copy(
        env!("CARGO_BIN_EXE_bru-worker"),
        prefix.join("libexec/bru-worker"),
    )
    .unwrap();
    let mut manager = bru::manager::Manager::open(&prefix).unwrap();
    let packages = bru::catalog::Catalog::new()
        .unwrap()
        .resolve(&["ca-certificates".into()])
        .await
        .unwrap();
    manager
        .install(packages, false, &Default::default(), &[])
        .await
        .unwrap();
    let bundle = prefix.join("etc/ca-certificates/cert.pem");
    assert!(
        bundle
            .canonicalize()
            .unwrap()
            .starts_with(prefix.join("pkg/ca-certificates"))
    );
    assert!(
        std::fs::read_to_string(bundle)
            .unwrap()
            .contains("-----BEGIN CERTIFICATE-----")
    );
}

#[tokio::test]
#[ignore = "downloads the Node dependency closure; run explicitly with --ignored --nocapture"]
async fn installs_node_with_npm_and_certificates() {
    let root = tempfile::Builder::new()
        .prefix("fb")
        .tempdir_in("/tmp")
        .unwrap();
    let prefix = root.path().canonicalize().unwrap();
    for dir in ["pkg", "tmp", "bin", "libexec", "etc"] {
        std::fs::create_dir_all(prefix.join(dir)).unwrap();
    }
    std::fs::copy(
        env!("CARGO_BIN_EXE_bru-worker"),
        prefix.join("libexec/bru-worker"),
    )
    .unwrap();
    let mut manager = bru::manager::Manager::open(&prefix).unwrap();
    let packages = bru::catalog::Catalog::new()
        .unwrap()
        .resolve(&["node".into()])
        .await
        .unwrap();
    manager.install_for_exec(packages.clone()).await.unwrap();
    assert!(manager.state.values().all(|r| !r.linked));
    assert!(
        manager
            .state
            .values()
            .flat_map(|r| r.links.keys())
            .all(|p| p.starts_with(prefix.join("opt")))
    );
    assert!(!prefix.join("bin/node").exists());
    assert!(!prefix.join("etc/ca-certificates/cert.pem").exists());
    let mut kegs = vec![prefix.join("pkg/node").join(&manager.state["node"].version)];
    kegs.extend(
        manager
            .state
            .iter()
            .filter(|(n, _)| *n != "node")
            .map(|(n, r)| prefix.join("pkg").join(n).join(&r.version)),
    );
    let env = bru::execute::environment(&kegs, std::env::vars_os().collect()).unwrap();
    for name in ["node", "npm", "npx"] {
        let output = std::process::Command::new(kegs[0].join("bin").join(name))
            .env_clear()
            .envs(&env)
            .arg("--version")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{name}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert!(!output.stdout.is_empty());
    }
    // An upgrade/reinstall of the same bottle must not activate exec-only packages.
    manager
        .install(packages.clone(), true, &Default::default(), &[])
        .await
        .unwrap();
    assert!(!prefix.join("bin/node").exists());
    manager
        .install(packages, false, &Default::default(), &[])
        .await
        .unwrap();
    for name in ["node", "npm", "npx"] {
        let output = std::process::Command::new(prefix.join("bin").join(name))
            .env("PATH", format!("{}/bin:/usr/bin:/bin", prefix.display()))
            .env("HOME", root.path())
            .arg("--version")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{name}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        assert!(!output.stdout.is_empty());
    }
    assert_eq!(
        prefix
            .join("etc/openssl@4/cert.pem")
            .canonicalize()
            .unwrap(),
        prefix
            .join("etc/ca-certificates/cert.pem")
            .canonicalize()
            .unwrap()
    );
    assert!(
        prefix
            .join("lib/node_modules/npm")
            .canonicalize()
            .unwrap()
            .starts_with(prefix.join("pkg/node"))
    );
}

#[tokio::test]
async fn same_version_rebuild_is_not_an_upgrade() {
    let root = tempfile::tempdir().unwrap();
    let mut manager = bru::manager::Manager::open(root.path()).unwrap();
    let hash = "a".repeat(64);
    let metadata = serde_json::json!({
        "name": "libarchive", "tap": "homebrew/core", "dependencies": [], "versions": {"stable": "1"},
        "bottle": {"stable": {"files": {"all": {
            "cellar": ":any_skip_relocation", "sha256": hash,
            "url": format!("https://ghcr.io/v2/homebrew/core/libarchive/blobs/sha256:{hash}")
        }}}}
    });
    manager.state.insert(
        "libarchive".into(),
        bru::manager::Record {
            version: "1".into(),
            sha256: "b".repeat(64),
            metadata: metadata.clone(),
            links: Default::default(),
            linked: true,
            explicit: Some(true),
        },
    );
    let package = bru::catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    assert!(!manager.state["libarchive"].outdated(&package));
    for upgrade in [false, true] {
        manager
            .install_with_approval(
                vec![package.clone()],
                upgrade,
                &Default::default(),
                &[],
                |_| panic!("a bottle-only rebuild must not request mutation approval"),
            )
            .await
            .unwrap();
    }
    assert_eq!(manager.state["libarchive"].sha256, "b".repeat(64));
    assert!(!root.path().join(".state/transaction.json").exists());
}
