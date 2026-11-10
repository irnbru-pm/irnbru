use bru::{
    catalog::{Catalog, Package},
    policy,
};
use serde::Serialize;
use std::{collections::BTreeMap, path::Path};

// A plan is diagnostic metadata, never an installation authorization or receipt.
const PREFIX: &str = "/opt/av/av5/bottles";

#[derive(Serialize)]
struct Plan {
    schema: u32,
    operation: &'static str,
    requested: &'static str,
    proposed_prefix: &'static str,
    packages: Vec<Candidate>,
}

#[derive(Serialize)]
struct Candidate {
    name: String,
    source: &'static str,
    version: String,
    bottle_tag: String,
    url: String,
    sha256: String,
    dependencies: Vec<String>,
}

fn request(args: &[String]) -> Result<(), String> {
    if args == ["jq"] {
        Ok(())
    } else {
        Err("usage: irnbru-plan jq (read-only; only jq is supported)".into())
    }
}

fn plan(packages: Vec<Package>) -> Result<Plan, String> {
    let mut by_name = BTreeMap::new();
    for package in packages {
        let name = package.formula.name.clone();
        // Stage one reviews only this closure; upstream expansion needs review.
        if !matches!(name.as_str(), "jq" | "oniguruma") {
            return Err(format!("unsupported dependency: {name}"));
        }
        if by_name.insert(name.clone(), package).is_some() {
            return Err(format!("duplicate package: {name}"));
        }
    }
    for package in by_name.values() {
        for dependency in package.formula.runtime_dependencies() {
            if !by_name.contains_key(&dependency) {
                return Err(format!("missing dependency: {dependency}"));
            }
        }
    }
    let formulas = by_name
        .iter()
        .map(|(name, p)| (name.clone(), p.formula.clone()))
        .collect();
    let order = zb_core::resolve_closure(&["jq".into()], &formulas).map_err(|e| e.to_string())?;
    if order.len() != by_name.len() {
        return Err("unexpected packages outside jq's closure".into());
    }
    let mut candidates = Vec::new();
    for name in order {
        let package = by_name.remove(&name).ok_or("incomplete dependency graph")?;
        let bottle = policy::core_bottle(&package.formula)?;
        if !bottle.is_pourable_into(Path::new(PREFIX)) {
            return Err(format!("{name}: bottle cannot relocate to {PREFIX}"));
        }
        candidates.push(Candidate {
            name,
            source: "homebrew/core",
            version: package.formula.effective_version(),
            dependencies: package.formula.runtime_dependencies(),
            bottle_tag: bottle.tag,
            url: bottle.url,
            sha256: bottle.sha256,
        });
    }
    Ok(Plan {
        schema: 1,
        operation: "plan-only",
        requested: "jq",
        proposed_prefix: PREFIX,
        packages: candidates,
    })
}

fn run() -> Result<(), String> {
    request(&std::env::args().skip(1).collect::<Vec<_>>())?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())?;
    let catalog = Catalog::new()?;
    let packages = runtime.block_on(catalog.resolve(&["jq".into()]))?;
    println!(
        "{}",
        serde_json::to_string_pretty(&plan(packages)?).map_err(|e| e.to_string())?
    );
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("irnbru-plan: {error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn package(name: &str, deps: &[&str]) -> Package {
        let sha = "a".repeat(64);
        bru::catalog::parse(
            &serde_json::to_vec(&json!({
                "name": name, "tap": "homebrew/core", "versions": {"stable":"1.0"},
                "dependencies": deps, "bottle":{"stable":{"files":{"all":{
                    "cellar":":any", "sha256":sha,
                    "url":format!("https://ghcr.io/v2/homebrew/core/{name}/blobs/sha256:{sha}")
                }}}}
            }))
            .unwrap(),
        )
        .unwrap()
    }

    #[test]
    fn emits_dependency_first_candidates_without_granting_authority() {
        let plan = plan(vec![
            package("jq", &["oniguruma"]),
            package("oniguruma", &[]),
        ])
        .unwrap();
        assert_eq!(
            plan.packages
                .iter()
                .map(|p| p.name.as_str())
                .collect::<Vec<_>>(),
            ["oniguruma", "jq"]
        );
        assert_eq!(plan.operation, "plan-only");
        assert_eq!(plan.packages[1].dependencies, ["oniguruma"]);
    }

    #[test]
    fn rejects_incomplete_duplicate_unreviewed_and_unrelated_graphs() {
        assert!(plan(vec![package("jq", &["oniguruma"])]).is_err());
        assert!(plan(vec![package("jq", &[]), package("jq", &[])]).is_err());
        assert!(plan(vec![package("gh", &[])]).is_err());
        assert!(plan(vec![package("jq", &[]), package("oniguruma", &[])]).is_err());
        assert!(
            plan(vec![
                package("jq", &["oniguruma"]),
                package("oniguruma", &["jq"])
            ])
            .is_err()
        );
    }

    #[test]
    fn rejects_other_sources_and_nonrelocatable_bottles() {
        let mut p = package("jq", &[]);
        p.formula.bottle.stable.files.get_mut("all").unwrap().url =
            "https://example.com/jq.tar.gz".into();
        assert!(plan(vec![p]).is_err());
        let mut p = package("jq", &[]);
        p.formula.bottle.stable.files.get_mut("all").unwrap().cellar =
            Some("/opt/homebrew/Cellar".into());
        assert!(plan(vec![p]).is_err());
    }

    #[test]
    fn rejects_mutations_and_non_catalog_arguments_before_network() {
        for args in [
            vec![],
            vec!["install", "jq"],
            vec!["gh"],
            vec!["../jq"],
            vec!["jq", "--prefix", "/tmp"],
        ] {
            assert!(request(&args.into_iter().map(str::to_owned).collect::<Vec<_>>()).is_err());
        }
        assert!(request(&["jq".into()]).is_ok());
    }
}
