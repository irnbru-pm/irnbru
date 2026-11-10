mod support;
use bru::{catalog, catalog::Package, manager::Manager};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{collections::BTreeSet, path::Path, process::Command};

fn setup() -> (tempfile::TempDir, Manager, support::BottleServer) {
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
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    (root, manager, server)
}

fn bottle(
    prefix: &Path,
    name: &str,
    version: &str,
    contents: &str,
    deps: &[&str],
    steps: Value,
) -> Package {
    let root = tempfile::tempdir().unwrap();
    let bin = root.path().join(name).join(version).join("bin");
    std::fs::create_dir_all(&bin).unwrap();
    std::fs::write(bin.join(name), contents).unwrap();
    let archive = root.path().join("bottle.tgz");
    assert!(
        Command::new("/usr/bin/tar")
            .arg("-czf")
            .arg(&archive)
            .arg("-C")
            .arg(root.path())
            .arg(name)
            .status()
            .unwrap()
            .success()
    );
    let hash = Sha256::digest(std::fs::read(&archive).unwrap())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();
    std::fs::copy(archive, prefix.join("fixtures").join(&hash)).unwrap();
    let metadata = json!({"name":name, "tap":"homebrew/core", "dependencies":deps,
        "versions":{"stable":version}, "post_install_steps":steps,
        "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation", "sha256":hash,
            "url":format!("https://ghcr.io/v2/homebrew/core/{name}/blobs/sha256:{hash}")}}}}});
    catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap()
}

#[tokio::test]
async fn replaces_same_version_and_repairs_identical_bottle_without_removing_dependents() {
    let (_root, mut manager, _server) = setup();
    let old = bottle(&manager.prefix, "fixture", "1", "old", &[], json!([]));
    let dependent = bottle(
        &manager.prefix,
        "dependent",
        "1",
        "dependent",
        &["fixture"],
        json!([]),
    );
    manager
        .install(
            vec![old, dependent],
            false,
            &BTreeSet::new(),
            &["dependent".into()],
        )
        .await
        .unwrap();
    let new = bottle(&manager.prefix, "fixture", "1", "rebuilt", &[], json!([]));
    for contents in ["old", "damaged"] {
        assert_eq!(
            std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
            contents
        );
        let approved = std::cell::Cell::new(false);
        manager
            .reinstall_with_approval(
                vec![new.clone()],
                &BTreeSet::new(),
                &["fixture".into()],
                |_| {
                    approved.set(true);
                    Ok(())
                },
            )
            .await
            .unwrap();
        assert!(approved.get());
        assert_eq!(
            std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
            "rebuilt"
        );
        assert_eq!(
            std::fs::read_to_string(manager.prefix.join("bin/dependent")).unwrap(),
            "dependent"
        );
        assert_eq!(manager.state["fixture"].explicit, Some(false));
        assert_eq!(manager.state["fixture"].metadata, new.metadata);
        assert!(!manager.prefix.join("pkg/fixture/1.reinstall").exists());
        assert!(!manager.prefix.join(".state/reinstall.json").exists());
        std::fs::write(manager.prefix.join("pkg/fixture/1/bin/fixture"), "damaged").unwrap();
    }
}

#[tokio::test]
async fn failed_reinstall_restores_files_links_and_receipt() {
    let (_root, mut manager, _server) = setup();
    let old = bottle(&manager.prefix, "fixture", "1", "original", &[], json!([]));
    manager
        .install(vec![old], false, &BTreeSet::new(), &["fixture".into()])
        .await
        .unwrap();
    let before = serde_json::to_value(&manager.state).unwrap();
    for version in ["1", "2"] {
        let broken = bottle(
            &manager.prefix,
            "fixture",
            version,
            "broken",
            &[],
            json!([
                {"type":"mkdir_p", "path":{"base":"homebrew_prefix", "path":"forbidden"}}
            ]),
        );
        let error = manager
            .reinstall_with_approval(vec![broken], &BTreeSet::new(), &["fixture".into()], |_| {
                Ok(())
            })
            .await
            .unwrap_err();
        assert!(error.to_string().contains("post-install failed"), "{error}");
        assert_eq!(serde_json::to_value(&manager.state).unwrap(), before);
        assert_eq!(
            std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
            "original"
        );
        assert!(!manager.prefix.join("pkg/fixture/1.reinstall").exists());
        assert!(!manager.prefix.join(".state/reinstall.json").exists());
        assert!(!manager.prefix.join(".state/preparing.json").exists());
        assert!(!manager.prefix.join("pkg/fixture/2").exists());
    }
    let prefix = manager.prefix.clone();
    drop(manager);
    assert_eq!(
        serde_json::to_value(&Manager::open(&prefix).unwrap().state).unwrap(),
        before
    );
}

#[tokio::test]
async fn reinstall_updates_version_and_preserves_exec_only_visibility() {
    let (_root, mut manager, _server) = setup();
    let old = bottle(&manager.prefix, "fixture", "1", "old", &[], json!([]));
    manager.install_for_exec(vec![old]).await.unwrap();
    let new = bottle(&manager.prefix, "fixture", "2", "new", &[], json!([]));
    manager
        .reinstall_with_approval(vec![new], &BTreeSet::new(), &["fixture".into()], |_| Ok(()))
        .await
        .unwrap();
    assert_eq!(manager.state["fixture"].version, "2");
    assert_eq!(manager.state["fixture"].explicit, Some(false));
    assert!(!manager.state["fixture"].linked);
    assert!(!manager.prefix.join("bin/fixture").exists());
    assert_eq!(
        std::fs::read_to_string(manager.prefix.join("opt/fixture/bin/fixture")).unwrap(),
        "new"
    );
    assert!(!manager.prefix.join("pkg/fixture/1").exists());
}

#[tokio::test]
async fn approval_and_service_holds_prevent_reinstall_mutations() {
    let (_root, mut manager, _server) = setup();
    let dep = bottle(&manager.prefix, "dependency", "1", "dep", &[], json!([]));
    let package = bottle(
        &manager.prefix,
        "fixture",
        "1",
        "old",
        &["dependency"],
        json!([]),
    );
    manager
        .install(vec![dep, package.clone()], false, &BTreeSet::new(), &[])
        .await
        .unwrap();
    for held in [
        BTreeSet::new(),
        BTreeSet::from(["fixture".into()]),
        BTreeSet::from(["dependency".into()]),
    ] {
        assert!(
            manager
                .reinstall_with_approval(
                    vec![package.clone()],
                    &held,
                    &["fixture".into()],
                    |_| Err("approval denied".into())
                )
                .await
                .is_err()
        );
        assert_eq!(
            std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
            "old"
        );
        assert!(!manager.prefix.join(".state/reinstall.json").exists());
    }
}

#[tokio::test]
async fn checksum_failure_leaves_installed_package_untouched() {
    let (_root, mut manager, _server) = setup();
    let package = bottle(&manager.prefix, "fixture", "1", "old", &[], json!([]));
    manager
        .install(vec![package.clone()], false, &BTreeSet::new(), &[])
        .await
        .unwrap();
    let mut metadata = package.metadata.clone();
    let original = metadata["bottle"]["stable"]["files"]["all"]["sha256"]
        .as_str()
        .unwrap();
    let bad_hash = "f".repeat(64);
    std::fs::copy(
        manager.prefix.join("fixtures").join(original),
        manager.prefix.join("fixtures").join(&bad_hash),
    )
    .unwrap();
    metadata["bottle"]["stable"]["files"]["all"]["sha256"] = json!(bad_hash);
    metadata["bottle"]["stable"]["files"]["all"]["url"] = json!(format!(
        "https://ghcr.io/v2/homebrew/core/fixture/blobs/sha256:{bad_hash}"
    ));
    let bad = catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    let error = manager
        .reinstall_with_approval(vec![bad], &BTreeSet::new(), &["fixture".into()], |_| Ok(()))
        .await
        .unwrap_err();
    assert!(
        error.to_string().to_lowercase().contains("checksum"),
        "{error}"
    );
    assert_eq!(
        std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
        "old"
    );
    assert_eq!(manager.state["fixture"].metadata, package.metadata);
    assert!(!manager.prefix.join(".state/reinstall.json").exists());
}

#[tokio::test]
async fn reinstall_selects_alias_and_reuses_rebuilt_dependency() {
    let (_root, mut manager, _server) = setup();
    let dep = bottle(
        &manager.prefix,
        "dependency",
        "1",
        "original dependency",
        &[],
        json!([]),
    );
    let mut package = bottle(
        &manager.prefix,
        "fixture",
        "1",
        "original",
        &["dependency"],
        json!([]),
    );
    package.metadata["aliases"] = json!(["alias"]);
    package = catalog::parse(&serde_json::to_vec(&package.metadata).unwrap()).unwrap();
    manager
        .install(
            vec![dep.clone(), package.clone()],
            false,
            &BTreeSet::new(),
            &["fixture".into()],
        )
        .await
        .unwrap();
    let rebuilt = bottle(
        &manager.prefix,
        "dependency",
        "1",
        "rebuilt dependency",
        &[],
        json!([]),
    );
    std::fs::remove_dir_all(manager.prefix.join("pkg/fixture/1")).unwrap();
    manager
        .reinstall_with_approval(
            vec![rebuilt, package],
            &BTreeSet::new(),
            &["alias".into()],
            |_| Ok(()),
        )
        .await
        .unwrap();
    assert_eq!(
        std::fs::read_to_string(manager.prefix.join("bin/fixture")).unwrap(),
        "original"
    );
    assert_eq!(
        std::fs::read_to_string(manager.prefix.join("bin/dependency")).unwrap(),
        "original dependency"
    );
    assert_eq!(manager.state["dependency"].metadata, dep.metadata);
    assert_eq!(manager.state["fixture"].explicit, Some(true));
}

#[tokio::test]
async fn install_upgrades_dependencies_but_respects_service_holds_and_approval() {
    let (_root, mut manager, _server) = setup();
    let old = bottle(&manager.prefix, "dep", "1", "old", &[], json!([]));
    manager
        .install(vec![old], false, &BTreeSet::new(), &[])
        .await
        .unwrap();
    let new = bottle(&manager.prefix, "dep", "2", "new", &[], json!([]));
    let app = bottle(&manager.prefix, "app", "1", "app", &["dep"], json!([]));
    let packages = vec![new.clone(), app.clone()];
    let error = manager
        .install(
            packages.clone(),
            false,
            &BTreeSet::from(["dep".into()]),
            &["app".into()],
        )
        .await
        .unwrap_err();
    assert!(error.to_string().contains("held by a managed service"));
    assert_eq!(manager.state["dep"].version, "1");
    assert!(!manager.state.contains_key("app"));

    let error = manager
        .install_with_approval(
            packages.clone(),
            false,
            &BTreeSet::new(),
            &["app".into()],
            |_| Err("denied".into()),
        )
        .await
        .unwrap_err();
    assert_eq!(error.to_string(), "denied");
    assert_eq!(manager.state["dep"].version, "1");
    assert!(!manager.state.contains_key("app"));

    // Execution and an explicit install of an outdated root retain their policy.
    assert!(manager.install_for_exec(packages.clone()).await.is_err());
    assert!(
        manager
            .install(vec![new], false, &BTreeSet::new(), &["dep".into()])
            .await
            .is_err()
    );
    manager
        .install(packages, false, &BTreeSet::new(), &["app".into()])
        .await
        .unwrap();
    assert_eq!(manager.state["dep"].version, "2");
    assert_eq!(manager.state["dep"].explicit, Some(false));
    assert_eq!(manager.state["app"].explicit, Some(true));
    assert_eq!(
        std::fs::read_to_string(manager.prefix.join("bin/dep")).unwrap(),
        "new"
    );
    assert!(manager.prefix.join("bin/app").exists());

    // A current held dependency must also prevent advancing its dependent.
    let other = bottle(&manager.prefix, "other", "1", "other", &["app"], json!([]));
    let error = manager
        .install(
            vec![app, other],
            false,
            &BTreeSet::from(["app".into()]),
            &["other".into()],
        )
        .await
        .unwrap_err();
    assert!(error.to_string().contains("held by a managed service"));
    assert!(!manager.state.contains_key("other"));
}
