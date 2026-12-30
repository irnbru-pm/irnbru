//! Exercise the helper's wire format against the actual worker, with no installation channel.
use serde_json::{Value, json};
use std::{
    io::Write,
    process::{Command, Output, Stdio},
};

fn query(cms: Option<&[u8]>, args: &[&str]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_bru-prepare"))
        .arg("--package-query")
        .env_clear()
        .env("HOME", "/var/empty")
        .env("PATH", "/usr/bin:/bin")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    input.write_all(&[u8::from(cms.is_some())]).unwrap();
    if let Some(cms) = cms {
        input.write_all(&(cms.len() as u32).to_be_bytes()).unwrap();
        input.write_all(cms).unwrap();
    }
    let inventory = json!({"packages":[
        {"name":"ca-certificates","version":"0"},
        {"name":"mise","version":"0"},
        {"name":"uv","version":"0"}
    ]});
    let _ = serde_json::to_writer(
        input,
        &json!({"args": args, "inventory": inventory, "managed": {}}),
    );
    child.wait_with_output().unwrap()
}

fn response(output: Output) -> Value {
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    serde_json::from_slice(&output.stdout).unwrap()
}

#[test]
fn signed_updates_and_tamper_rejection() {
    let mut cms = std::fs::read("preparation/core-post-install/pins.cms").unwrap();
    let source: Value =
        serde_json::from_slice(&std::fs::read("preparation/core-post-install/pins.json").unwrap())
            .unwrap();
    let result = response(query(Some(&cms), &["check"]));
    assert_eq!(
        result["packages"][0]["latest"],
        source["ca-certificates"]["versions"]["stable"]
    );
    assert_eq!(result["packages"][0]["status"], "available");
    let vendors: Value = serde_json::from_slice(
        &std::fs::read("preparation/core-post-install/vendors.json").unwrap()
    ).unwrap();
    for name in ["mise", "uv"] {
        let row = result["packages"].as_array().unwrap().iter()
            .find(|item| item["name"] == name).unwrap();
        assert_eq!(row["latest"], vendors[name]["version"]);
        assert_eq!(row["status"], "available");
    }
    let named = response(query(Some(&cms), &["upgrade", "gh", "--allow-running"]));
    assert_eq!(named["operation"], "managed-upgrade-running");
    assert_eq!(named["subject"], "gh");
    cms[4096] ^= 1;
    let rejected = query(Some(&cms), &["check"]);
    assert!(!rejected.status.success());
    assert!(rejected.stdout.is_empty());
}

#[test]
fn local_planning_needs_no_catalog_and_cannot_dispatch_private_worker_routes() {
    let install = response(query(
        None,
        &["install", "homebrew/core/tree", "jq", "tree"],
    ));
    assert_eq!(install["operation"], "bottle-install");
    assert_eq!(install["subject"], "tree\njq");
    assert_eq!(response(query(None, &["cleanup"]))["operation"], "cleanup");
    for args in [
        &["--isolated", "/tmp"][..],
        &["uninstall", "bru"],
        &["install", "../escape"],
    ] {
        let result = response(query(None, args));
        assert!(result["operation"].is_null());
        assert!(result["failure"].is_string() || result["error"].is_string());
    }
}
