mod support;
use bru::{catalog, manager::Manager};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    path::Path,
    process::{Command, Stdio},
};

fn prefix() -> tempfile::TempDir {
    let root = tempfile::tempdir().unwrap();
    for dir in ["pkg", "tmp", "bin", "libexec", "etc", "fixtures"] {
        std::fs::create_dir_all(root.path().join(dir)).unwrap();
    }
    std::fs::copy(
        env!("CARGO_BIN_EXE_bru-worker"),
        root.path().join("libexec/bru-worker"),
    )
    .unwrap();
    root
}
fn bottle(prefix: &Path, name: &str, deps: &[&str], steps: Value) -> Value {
    let source = tempfile::tempdir().unwrap();
    let bin = source.path().join(name).join("1/bin");
    std::fs::create_dir_all(&bin).unwrap();
    std::fs::write(bin.join(name), name).unwrap();
    let archive = source.path().join("bottle.tgz");
    assert!(
        Command::new("/usr/bin/tar")
            .arg("-czf")
            .arg(&archive)
            .arg("-C")
            .arg(source.path())
            .arg(name)
            .status()
            .unwrap()
            .success()
    );
    let hash = Sha256::digest(std::fs::read(&archive).unwrap())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect::<String>();
    std::fs::copy(archive, prefix.join(format!("fixtures/{hash}"))).unwrap();
    json!({"name":name,"tap":"homebrew/core","dependencies":deps,"versions":{"stable":"1"},
        "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation","sha256":hash,
        "url":format!("https://ghcr.io/v2/homebrew/core/{name}/blobs/sha256:{hash}")}}}},"post_install_steps":steps})
}

#[test]
fn child_installer() {
    let Some(prefix) = std::env::var_os("BRU_TEST_INSTALL_PREFIX") else {
        return;
    };
    let prefix = std::path::PathBuf::from(prefix).canonicalize().unwrap();
    let mirror = std::env::var("BRU_TEST_BOTTLE_SERVER").unwrap();
    let packages: Vec<Value> =
        serde_json::from_slice(&std::fs::read(prefix.join("fixtures.json")).unwrap()).unwrap();
    let packages = packages
        .iter()
        .map(|p| catalog::parse(&serde_json::to_vec(p).unwrap()).unwrap())
        .collect();
    bru::cancel::install().unwrap();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(mirror);
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let result = runtime.block_on(manager.install(packages, false, &Default::default(), &[]));
    if bru::cancel::requested() {
        assert!(result.is_err());
        drop(manager);
        std::process::exit(bru::cancel::exit_code());
    }
    result.unwrap();
}

#[test]
fn simultaneous_installers_reuse_packages_and_activate_dependencies_first() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let a = bottle(&prefix, "fixture-a", &[], json!([]));
    let b = bottle(
        &prefix,
        "fixture-b",
        &["fixture-a"],
        json!([
            {"type":"run","command":{"path":"/bin/test"},"args":["-f","{{HOMEBREW_PREFIX}}/opt/fixture-a/bin/fixture-a"]}
        ]),
    );
    std::fs::write(
        prefix.join("fixtures.json"),
        serde_json::to_vec(&[a, b]).unwrap(),
    )
    .unwrap();
    let spawn = || {
        Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "child_installer", "--nocapture"])
            .env("BRU_TEST_INSTALL_PREFIX", &prefix)
            .env("BRU_TEST_BOTTLE_SERVER", &server.url)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap()
    };
    let first = spawn();
    let second = spawn();
    let first = first.wait_with_output().unwrap();
    let second = second.wait_with_output().unwrap();
    assert!(
        first.status.success(),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    assert!(
        second.status.success(),
        "{}",
        String::from_utf8_lossy(&second.stderr)
    );
    let logs = format!(
        "{}{}",
        String::from_utf8_lossy(&first.stderr),
        String::from_utf8_lossy(&second.stderr)
    );
    for name in ["fixture-a", "fixture-b"] {
        let keg = prefix.join("pkg").join(name).join("1");
        assert_eq!(logs.matches(&format!("{}\n", keg.display())).count(), 1);
    }
    let manager = Manager::open(&prefix).unwrap();
    assert_eq!(manager.state.len(), 2);
    assert_eq!(
        std::fs::read_to_string(prefix.join("bin/fixture-a")).unwrap(),
        "fixture-a"
    );
    assert_eq!(
        std::fs::read_to_string(prefix.join("bin/fixture-b")).unwrap(),
        "fixture-b"
    );
    assert!(!prefix.join(".state/transaction.json").exists());
    assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
}

#[tokio::test]
async fn failed_later_staging_preserves_completed_installs_and_cleans_temporary_directories() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let a = bottle(&prefix, "fixture-a", &[], json!([]));
    let b = bottle(&prefix, "fixture-b", &[], json!([]));
    let hash = b["bottle"]["stable"]["files"]["all"]["sha256"]
        .as_str()
        .unwrap();
    std::fs::write(prefix.join(format!("fixtures/{hash}")), b"invalid archive").unwrap();
    let packages = [a, b]
        .iter()
        .map(|p| catalog::parse(&serde_json::to_vec(p).unwrap()).unwrap())
        .collect();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    assert!(
        manager
            .install(packages, false, &Default::default(), &[])
            .await
            .is_err()
    );
    assert!(manager.state.contains_key("fixture-a"));
    assert!(!manager.state.contains_key("fixture-b"));
    assert!(prefix.join("bin/fixture-a").exists());
    assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
    assert!(!prefix.join("pkg/fixture-b").exists());
}

#[tokio::test]
async fn activates_ready_dependencies_while_later_downloads_are_still_running() {
    check_install_pipeline(false).await;
}

#[tokio::test]
async fn downloads_continue_while_a_hook_is_running_on_a_single_threaded_runtime() {
    check_install_pipeline(true).await;
}

async fn check_install_pipeline(wait_for_hook: bool) {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let steps = if wait_for_hook {
        json!([{"type":"run","command":{"path":"/bin/sh"},"args":["-c",
            "touch \"$1/hook-started\"; i=0; while [ $i -lt 500 ]; do for f in \"$2\"/tmp/pour-*/fixture-b/1/bin/fixture-b; do [ -f \"$f\" ] && exit 0; done; i=$((i+1)); sleep 0.01; done; exit 1",
            "sh","{{prefix}}","{{HOMEBREW_PREFIX}}"]}])
    } else {
        json!([])
    };
    let a = bottle(&prefix, "fixture-a", &[], steps);
    let b = bottle(&prefix, "fixture-b", &["fixture-a"], json!([]));
    let hash = b["bottle"]["stable"]["files"]["all"]["sha256"]
        .as_str()
        .unwrap();
    let hold = prefix.join(format!("fixtures/hold-{hash}"));
    std::fs::write(&hold, b"").unwrap();
    let packages = [a, b]
        .iter()
        .map(|p| catalog::parse(&serde_json::to_vec(p).unwrap()).unwrap())
        .collect();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    let ready_path = prefix.join(if wait_for_hook {
        "pkg/fixture-a/1/hook-started"
    } else {
        "bin/fixture-a"
    });
    let observe = async {
        let ready = tokio::time::timeout(std::time::Duration::from_secs(5), async {
            while !ready_path.exists() {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
        })
        .await;
        // Always release the stalled response so a failing assertion cannot strand workers.
        std::fs::remove_file(hold).unwrap();
        ready
    };
    let held = Default::default();
    let (result, ready) = tokio::join!(manager.install(packages, false, &held, &[]), observe);
    assert!(
        ready.is_ok(),
        "activation waited for the stalled later download"
    );
    result.unwrap();
    assert!(manager.state.contains_key("fixture-a"));
    assert!(manager.state.contains_key("fixture-b"));
}

#[tokio::test]
async fn explicit_installs_survive_reuse_upgrades_and_state_reload() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let a = bottle(&prefix, "fixture-a", &[], json!([]));
    let mut b = bottle(&prefix, "fixture-b", &["fixture-a"], json!([]));
    b["aliases"] = json!(["alias-b"]);
    let packages: Vec<_> = [a, b]
        .iter()
        .map(|p| catalog::parse(&serde_json::to_vec(p).unwrap()).unwrap())
        .collect();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    manager.install_for_exec(packages.clone()).await.unwrap();
    assert!(manager.state.values().all(|r| r.explicit == Some(false)));
    manager
        .install(
            packages.clone(),
            false,
            &Default::default(),
            &["alias-b".into()],
        )
        .await
        .unwrap();
    assert_eq!(manager.state["fixture-a"].explicit, Some(false));
    assert_eq!(manager.state["fixture-b"].explicit, Some(true));
    manager
        .install(
            vec![packages[0].clone()],
            false,
            &Default::default(),
            &["fixture-a".into()],
        )
        .await
        .unwrap();
    manager
        .install(packages.clone(), true, &Default::default(), &[])
        .await
        .unwrap();
    drop(manager);
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    assert!(manager.state.values().all(|r| r.explicit == Some(true)));
    manager.uninstall("fixture-b", &Default::default()).unwrap();
    manager.uninstall("fixture-a", &Default::default()).unwrap();
    manager
        .install(packages, false, &Default::default(), &["fixture-b".into()])
        .await
        .unwrap();
    assert_eq!(manager.state["fixture-a"].explicit, Some(false));
    assert_eq!(manager.state["fixture-b"].explicit, Some(true));
}

#[test]
fn legacy_state_infers_roots_but_preserves_recorded_intent() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let _server = support::BottleServer::new(prefix.join("fixtures"));
    std::fs::create_dir_all(prefix.join(".state")).unwrap();
    let record = |name: &str, deps: &[&str], linked: bool| {
        json!({
            "version": "1", "sha256": "hash", "links": {}, "linked": linked,
            "metadata": {"name": name, "versions": {"stable": "1"}, "dependencies": deps,
            "bottle": {"stable": {"files": {}}}}
        })
    };
    let mut records = json!({
        "app": record("app", &["dep"], true),
        "dep": record("dep", &["leaf"], true),
        "leaf": record("leaf", &[], true),
        "exec": record("exec", &[], false)
    });
    let path = prefix.join(".state/packages.json");
    std::fs::write(&path, serde_json::to_vec(&records).unwrap()).unwrap();
    let state = bru::manager::read_state(&prefix).unwrap();
    assert_eq!(state["app"].explicit, Some(true));
    for name in ["dep", "leaf", "exec"] {
        assert_eq!(state[name].explicit, Some(false));
    }
    records["dep"]["explicit"] = json!(true);
    records["app"]["explicit"] = json!(false);
    std::fs::write(&path, serde_json::to_vec(&records).unwrap()).unwrap();
    let state = bru::manager::read_state(&prefix).unwrap();
    assert_eq!(state["dep"].explicit, Some(true));
    assert_eq!(state["app"].explicit, Some(false));
}

#[tokio::test]
async fn approval_follows_validation_and_only_runs_for_changes() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let metadata = bottle(&prefix, "fixture-a", &[], json!([]));
    let package = catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    let requested = ["fixture-a".into()];
    manager
        .install(
            vec![package.clone()],
            false,
            &Default::default(),
            &requested,
        )
        .await
        .unwrap();
    manager
        .install_with_approval(
            vec![package.clone()],
            false,
            &Default::default(),
            &requested,
            |_| panic!("already-installed packages must not request approval"),
        )
        .await
        .unwrap();

    let mut changed = package.clone();
    changed.formula.bottle.stable.files.clear();
    assert!(
        manager
            .install_with_approval(vec![changed], false, &Default::default(), &[], |_| {
                panic!("invalid packages must not request approval")
            })
            .await
            .is_err()
    );

    manager.state.get_mut("fixture-a").unwrap().explicit = Some(false);
    let mut changed = package.clone();
    changed.formula.bottle.stable.files.clear();
    assert!(
        manager
            .install_with_approval(
                vec![package.clone(), changed],
                false,
                &Default::default(),
                &requested,
                |_| { panic!("the entire request must be validated before approval") }
            )
            .await
            .is_err()
    );
    assert_eq!(manager.state["fixture-a"].explicit, Some(false));
    let error = manager
        .install_with_approval(
            vec![package.clone()],
            false,
            &Default::default(),
            &requested,
            |manager| {
                assert_eq!(manager.state["fixture-a"].explicit, Some(false));
                Err("approval denied".into())
            },
        )
        .await
        .unwrap_err();
    assert_eq!(error.to_string(), "approval denied");
    assert_eq!(manager.state["fixture-a"].explicit, Some(false));
}

#[tokio::test]
async fn denied_install_does_not_download_or_publish() {
    let root = prefix();
    let prefix = root.path().canonicalize().unwrap();
    let server = support::BottleServer::new(prefix.join("fixtures"));
    let metadata = bottle(&prefix, "fixture-a", &[], json!([]));
    let package = catalog::parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.downloader =
        zb_io::network::download::StreamingDownloader::default().with_mirror(server.url.clone());
    let mut approvals = 0;
    let error = manager
        .install_with_approval(vec![package], false, &Default::default(), &[], |_| {
            approvals += 1;
            Err("approval denied".into())
        })
        .await
        .unwrap_err();
    assert_eq!(approvals, 1);
    assert_eq!(error.to_string(), "approval denied");
    assert!(manager.state.is_empty());
    assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
    assert_eq!(std::fs::read_dir(prefix.join("pkg")).unwrap().count(), 0);
}

fn wait_until(mut condition: impl FnMut() -> bool) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while !condition() {
        assert!(std::time::Instant::now() < deadline, "timed out");
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}
fn spawn_installer(
    prefix: &Path,
    server: &support::BottleServer,
    packages: &[Value],
) -> std::process::Child {
    std::fs::write(
        prefix.join("fixtures.json"),
        serde_json::to_vec(packages).unwrap(),
    )
    .unwrap();
    Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "child_installer", "--nocapture"])
        .env("BRU_TEST_INSTALL_PREFIX", prefix)
        .env("BRU_TEST_BOTTLE_SERVER", &server.url)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap()
}

#[test]
fn interrupted_downloads_release_lock_and_clean_staging() {
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGKILL] {
        let root = prefix();
        let prefix = root.path().canonicalize().unwrap();
        let server = support::BottleServer::new(prefix.join("fixtures"));
        let package = bottle(&prefix, "fixture", &[], json!([]));
        std::fs::write(prefix.join("fixtures/hold"), b"").unwrap();
        let mut child = spawn_installer(&prefix, &server, std::slice::from_ref(&package));
        wait_until(|| prefix.join("fixtures/get-started").exists());
        wait_until(|| std::fs::read_dir(prefix.join("tmp")).unwrap().count() > 0);
        assert_eq!(unsafe { libc::kill(child.id() as i32, signal) }, 0);
        wait_until(|| child.try_wait().unwrap().is_some());
        let output = child.wait_with_output().unwrap();
        if signal != libc::SIGKILL {
            assert_eq!(
                output.status.code(),
                Some(128 + signal),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
            assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
        }
        let manager = Manager::open(&prefix).unwrap();
        assert!(manager.state.is_empty());
        assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
        drop(manager);
        std::fs::remove_file(prefix.join("fixtures/hold")).unwrap();
        let result = spawn_installer(&prefix, &server, &[package])
            .wait_with_output()
            .unwrap();
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
}

#[test]
fn interrupted_hooks_are_joined_and_forced_death_keeps_the_lock_with_helpers() {
    use std::os::fd::AsRawFd;
    for signal in [libc::SIGINT, libc::SIGKILL] {
        let root = prefix();
        let prefix = root.path().canonicalize().unwrap();
        let server = support::BottleServer::new(prefix.join("fixtures"));
        let package = bottle(
            &prefix,
            "fixture",
            &[],
            json!([
                {"type":"run", "command":{"path":"/bin/sh"},
                    "args":["-c", "echo $$ > {{prefix}}/hook.pid; /bin/sleep 30"]}
            ]),
        );
        let mut child = spawn_installer(&prefix, &server, &[package]);
        let ready = prefix.join("pkg/fixture/1/hook.pid");
        wait_until(|| {
            ready.exists() && std::fs::read_to_string(&ready).is_ok_and(|s| !s.trim().is_empty())
        });
        let pid: i32 = std::fs::read_to_string(&ready)
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        let group = unsafe { libc::getpgid(pid) };
        assert!(group > 0);
        assert_eq!(unsafe { libc::kill(child.id() as i32, signal) }, 0);
        wait_until(|| child.try_wait().unwrap().is_some());
        let output = child.wait_with_output().unwrap();
        if signal == libc::SIGKILL {
            let lock = std::fs::File::options()
                .read(true)
                .write(true)
                .open(prefix.join(".state/install.lock"))
                .unwrap();
            assert_eq!(
                unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) },
                -1,
                "a surviving hook must retain the install lock"
            );
            assert_eq!(
                std::io::Error::last_os_error().kind(),
                std::io::ErrorKind::WouldBlock
            );
            assert_eq!(unsafe { libc::kill(-group, libc::SIGKILL) }, 0);
        } else {
            assert_eq!(
                output.status.code(),
                Some(130),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
        }
        let manager = Manager::open(&prefix).unwrap();
        assert!(manager.state.is_empty());
        assert!(!prefix.join("pkg/fixture/1").exists());
        assert!(!prefix.join(".state/preparing.json").exists());
        assert_eq!(std::fs::read_dir(prefix.join("tmp")).unwrap().count(), 0);
    }
}

#[test]
fn child_committer() {
    let Some(prefix) = std::env::var_os("BRU_TEST_COMMIT_PREFIX") else {
        return;
    };
    bru::cancel::install().unwrap();
    let prefix = std::path::PathBuf::from(prefix);
    let after = serde_json::from_slice(&std::fs::read(prefix.join("after.json")).unwrap()).unwrap();
    let mut manager = Manager::open(&prefix).unwrap();
    manager.commit(after).unwrap();
    drop(manager);
    if bru::cancel::requested() {
        std::process::exit(bru::cancel::exit_code());
    }
}

#[test]
fn interruption_during_real_activation_finishes_or_recovers_the_transaction() {
    use std::collections::BTreeMap;
    for signal in [libc::SIGINT, libc::SIGKILL] {
        let root = prefix();
        let prefix = root.path().canonicalize().unwrap();
        let state = |version: &str| {
            let keg = prefix.join("pkg/fixture").join(version);
            std::fs::create_dir_all(&keg).unwrap();
            let target = keg.join("payload");
            std::fs::write(&target, version).unwrap();
            BTreeMap::from([(
                "fixture".into(),
                bru::manager::Record {
                    version: version.into(),
                    sha256: "a".repeat(64),
                    metadata: json!({}),
                    linked: true,
                    explicit: Some(true),
                    links: (0..512)
                        .map(|n| (prefix.join(format!("bin/fixture-{n}")), target.clone()))
                        .collect(),
                },
            )])
        };
        let before = state("1");
        let after = state("2");
        let mut manager = Manager::open(&prefix).unwrap();
        manager.commit(before).unwrap();
        drop(manager);
        std::fs::write(
            prefix.join("after.json"),
            serde_json::to_vec(&after).unwrap(),
        )
        .unwrap();
        let mut child = Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "child_committer", "--nocapture"])
            .env("BRU_TEST_COMMIT_PREFIX", &prefix)
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        wait_until(|| prefix.join(".state/transaction.json").exists());
        assert_eq!(unsafe { libc::kill(child.id() as i32, signal) }, 0);
        wait_until(|| child.try_wait().unwrap().is_some());
        let output = child.wait_with_output().unwrap();
        if signal == libc::SIGINT {
            assert_eq!(
                output.status.code(),
                Some(130),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
        }
        let manager = Manager::open(&prefix).unwrap();
        let expected = if signal == libc::SIGINT { "2" } else { "1" };
        assert_eq!(manager.state["fixture"].version, expected);
        for n in 0..512 {
            assert_eq!(
                std::fs::read_to_string(prefix.join(format!("bin/fixture-{n}"))).unwrap(),
                expected
            );
        }
        assert!(!prefix.join(".state/transaction.json").exists());
    }
}
