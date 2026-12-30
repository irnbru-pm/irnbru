//! Replay one bulk Homebrew index through the installer, one fresh install per root.
use super::*;
use std::fs;

#[tokio::test]
#[ignore = "requires a Homebrew formula.json snapshot and an output path"]
async fn audit_core_installs() -> crate::Result<()> {
    let entries: Vec<Value> = serde_json::from_slice(&fs::read(std::env::var("FORMULA_INDEX")?)?)?;
    let revision = entries.first().ok_or("empty index")?["tap_git_head"].clone();
    // Reproduce the length-prefixed catalog supplied by the helper.
    let cms = fs::read("preparation/core-post-install/pins.cms")?;
    let mut framed = (cms.len() as u32).to_be_bytes().to_vec();
    framed.extend(cms);
    receive_catalog(framed.as_slice())?;
    let mut catalog = Catalog::new()?;
    // Never fall back to live lookups for rejected or missing nodes.
    catalog.base_url.clear();
    let mut roots = BTreeSet::new();
    let mut rejected = BTreeMap::new();
    let mut eligible = BTreeSet::new();
    for metadata in entries {
        let name = metadata["name"].as_str().ok_or("missing name")?.to_owned();
        assert_eq!(metadata["tap"], "homebrew/core");
        assert!(roots.insert(name.clone()), "duplicate {name}");
        let files = &metadata["bottle"]["stable"]["files"];
        if metadata["disabled"] != true
            && !requires_linux(&metadata)
            && (files.get("arm64_golden_gate").is_some() || files.get("all").is_some())
        {
            eligible.insert(name.clone());
        }
        // Let find() select signed pins and special sources as usual.
        if matches!(name.as_str(), "mise" | "uv" | "gh") || catalog.pins.get()?.find(&name)?.is_some() {
            continue;
        }
        match parse_metadata(metadata) {
            Ok(package) => {
                catalog.dynamic.insert(name, package);
            }
            Err(error) => {
                rejected.insert(name, error);
            }
        }
    }

    let mut passed = Vec::new();
    let mut separate = Vec::new();
    let mut blocked = BTreeMap::new();
    for name in roots {
        if bru_types::managed_tool(&name).is_some()
            || matches!(name.as_str(), "bru" | "mise" | "uv")
        {
            separate.push(name);
            continue;
        }
        // Report a root's own bottle rejection even if an earlier dependency
        // in the resolver's sort order also lacks a compatible bottle.
        let direct = catalog.find(&name).await;
        let error = match direct {
            Ok(Some(package)) => package.archive().err(),
            Ok(None) => Some("missing formula".into()),
            Err(error) => Some(rejected.get(&name).cloned().unwrap_or(error)),
        };
        if let Some(error) = error {
            blocked.insert(name.clone(), BTreeMap::from([(name, error)]));
            continue;
        }
        let (packages, mut failures) = catalog
            .batch_inputs(std::slice::from_ref(&name), &BTreeMap::new(), false)
            .await?;
        // The privileged installer never accepts managed command names as bottles.
        for package in packages {
            let dep = package.formula.name;
            if bru_types::managed_tool(&dep).is_some() {
                failures
                    .entry(dep)
                    .or_insert_with(|| "requires managed installation".into());
            }
        }
        for (node, reason) in &mut failures {
            if let Some(error) = rejected.get(node) {
                *reason = error.clone();
            }
        }
        if failures.is_empty() {
            passed.push(name);
        } else {
            blocked.insert(name, failures);
        }
    }
    println!(
        "{} passed, {} blocked, {} separate",
        passed.len(),
        blocked.len(),
        separate.len()
    );
    let regressions: Vec<_> = blocked
        .keys()
        .filter(|name| eligible.contains(*name))
        .collect();
    let report = serde_json::json!({
        "eligible_blocked": regressions,
        "revision": revision, "passed": passed, "blocked": blocked, "separate": separate
    });
    fs::write(
        std::env::var("CORE_REPORT")?,
        serde_json::to_vec_pretty(&report)?,
    )?;
    assert!(
        regressions.is_empty(),
        "blocked macOS formulae: {regressions:?}"
    );
    Ok(())
}
