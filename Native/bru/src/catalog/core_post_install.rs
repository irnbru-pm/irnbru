//! Audit live Homebrew data without changing the resolver's reviewed inputs.
use std::{path::Path, sync::Arc};

use serde::Serialize;
use serde_json::json;
use zb_core::{PostInstallStep, SelectedBottle, StepAction};

use super::*;

const CATALOG_LIMIT: usize = 64 * 1024 * 1024;

#[derive(Serialize)]
pub struct Report {
    catalog_revision: String,
    eligible_formulae: usize,
    supported_hooks: Vec<String>,
    out_of_scope_hooks: BTreeMap<String, String>,
    rejected_hooks: BTreeMap<String, Rejection>,
    affected_dependents: BTreeMap<String, BTreeSet<String>>,
    newly_rejected: Vec<String>,
    missing_pins: BTreeMap<String, MissingPin>,
    pin_drift: BTreeMap<String, BTreeMap<String, Change>>,
}

#[derive(Serialize)]
struct Rejection {
    reason: String,
    recipe: Value,
}

#[derive(Serialize)]
struct Change {
    reviewed: Value,
    upstream: Value,
}

fn has_hook(metadata: &Value) -> bool {
    metadata["post_install_defined"] == true
        || !matches!(&metadata["post_install_steps"], Value::Null)
            && metadata["post_install_steps"] != json!([])
}

#[derive(Serialize)]
struct MissingPin {
    target: String,
    reason: &'static str,
}

// Compare the accepted recipe with the original input. A handler can replace
// an operation with a notice, or remove it from the staged recipe altogether.
fn custom_recipe(package: &Package) -> Option<&'static str> {
    let steps = &package.formula.post_install_steps;
    for step in steps {
        match step.action {
            StepAction::Run { .. } => return Some("reviewed script exemption"),
            StepAction::ConfigureGccRuntime | StepAction::ConfigureClangSystem => {
                return Some("compiler runtime configuration");
            }
            _ => {}
        }
    }
    match serde_json::from_value::<Vec<PostInstallStep>>(
        package.metadata["post_install_steps"].clone(),
    ) {
        Ok(original) if original == *steps => None,
        _ if steps.is_empty() => Some("post-install steps omitted during staging"),
        _ => Some("post-install recipe rewritten during staging"),
    }
}

// These bottle-specific repairs also run without an upstream post-install recipe.
fn custom_staging(name: &str) -> Option<&'static str> {
    match name {
        "iamy" | "rosa-cli" | "sapling" | "sugarjar" | "composer" | "fastlane" | "terminal-notifier" | "hunspell" | "qt" | "ruby"
        | "ca-certificates" | "dbus" | "texinfo" | "bazel" | "kafka" | "planetiler" => {
            Some("formula-specific bottle preparation")
        }
        _ if name.starts_with("bazel@") => Some("versioned Bazel bottle preparation"),
        _ => None,
    }
}

// Compare sparse pins and the Homebrew index using the same macOS defaults.
fn review_value(metadata: &Value, field: &str) -> Value {
    if let Some(value) = metadata.get(field) {
        let mut value = value.clone();
        if field == "variations" && let Some(platforms) = value.as_object_mut() {
            platforms.retain(|platform, _| !platform.ends_with("_linux"));
        }
        return value;
    }
    match field {
        "aliases" | "oldnames" | "requirements" | "build_dependencies" | "uses_from_macos"
        | "post_install_steps" => json!([]),
        "variations" => json!({}),
        "keg_only" | "post_install_defined" => json!(false),
        _ => Value::Null,
    }
}

fn dependent_roots<'a>(
    name: &'a str,
    edges: &BTreeMap<&str, BTreeSet<&'a str>>,
) -> BTreeSet<&'a str> {
    let mut visited = BTreeSet::from([name]);
    let mut pending = vec![name];
    while let Some(package) = pending.pop() {
        for dependent in edges.get(package).into_iter().flatten() {
            if visited.insert(dependent) {
                pending.push(dependent);
            }
        }
    }
    visited.remove(name);
    visited
}

impl Report {
    pub fn has_changes(&self) -> bool {
        !self.missing_pins.is_empty()
            || !self.newly_rejected.is_empty()
            || !self.pin_drift.is_empty()
    }
}

impl Catalog {
    pub async fn check_core_post_install(&self, snapshot: Option<&Path>, review_path: &Path) -> crate::Result<Report> {
        // The audit must see pending review changes in the checkout, even before publication.
        let pins = core_pins::Snapshot::parse(&std::fs::read_to_string(review_path)?)?;
        let index = if let Some(path) = snapshot {
            serde_json::from_reader(std::io::BufReader::new(std::fs::File::open(path)?))?
        } else {
            self.json(&format!("{}.json", self.base_url), CATALOG_LIMIT)
                .await?
                .ok_or("formula index unavailable")?
        };
        let entries = index
            .as_array()
            .filter(|entries| !entries.is_empty())
            .ok_or("expected a nonempty Homebrew formula index")?;
        let mut report = Report {
            catalog_revision: entries[0]["tap_git_head"]
                .as_str()
                .unwrap_or_default()
                .into(),
            eligible_formulae: 0,
            supported_hooks: Vec::new(),
            out_of_scope_hooks: BTreeMap::new(),
            rejected_hooks: BTreeMap::new(),
            affected_dependents: BTreeMap::new(),
            newly_rejected: Vec::new(),
            missing_pins: BTreeMap::new(),
            pin_drift: BTreeMap::new(),
        };
        let mut upstream = BTreeMap::new();
        let mut aliases = BTreeMap::new();
        let mut dependencies = BTreeMap::new();
        for metadata in entries {
            let name = metadata["name"].as_str().ok_or("formula missing name")?;
            if metadata["tap"] != "homebrew/core" || policy::core_name(name).is_err() {
                continue;
            }
            if upstream.insert(name, metadata).is_some() {
                return Err(format!("duplicate core formula {name}").into());
            }
            let has_hook = has_hook(metadata);
            let eligible = if matches!(name, "bru" | "gh" | "awscli") {
                Err("managed separately by IrnBru".into())
            } else if metadata["disabled"] == true {
                Err("formula is disabled upstream".into())
            } else if requires_linux(metadata) {
                Err("formula requires Linux".into())
            } else if metadata["bottle"]["stable"]["files"].is_null() {
                Err("no stable bottle".into())
            } else {
                let formula = core_formula(metadata).map_err(|e| format!("{name}: {e}"))?;
                policy::core_bottle(&formula).map(|bottle| (formula, bottle.tag))
            };
            let (formula, target) = match eligible {
                Ok(formula) => formula,
                Err(reason) => {
                    if has_hook {
                        report.out_of_scope_hooks.insert(name.into(), reason);
                    }
                    continue;
                }
            };
            report.eligible_formulae += 1;
            for alias in formula.aliases.iter().chain(&formula.oldnames) {
                aliases.entry(alias.clone()).or_insert(name);
            }
            dependencies.insert(name, formula.runtime_dependencies());
            let mut reason = custom_staging(name);
            if has_hook {
                let preflight = parse_metadata(metadata.clone()).and_then(|mut package| {
                    crate::preparation::validate_package(&mut package)
                        .map_err(|e| e.to_string())?;
                    Ok(custom_recipe(&package))
                });
                match preflight {
                    Ok(custom) => {
                        reason = custom.or(reason);
                        report.supported_hooks.push(name.into());
                    }
                    Err(reason) => {
                        let rejection = Rejection {
                            reason,
                            recipe: if metadata["post_install_defined"] == true
                                && (metadata["post_install_steps"].is_null()
                                    || metadata["post_install_steps"] == json!([]))
                            {
                                json!({"post_install_defined": true})
                            } else {
                                metadata["post_install_steps"].clone()
                            },
                        };
                        report.newly_rejected.push(name.into());
                        report.rejected_hooks.insert(name.into(), rejection);
                    }
                }
            }
            if let Some(reason) = reason
                && !pins.entries.contains_key(name)
            {
                report
                    .missing_pins
                    .insert(name.into(), MissingPin { target, reason });
            }
        }
        let mut reverse = BTreeMap::<_, BTreeSet<_>>::new();
        for (name, deps) in &dependencies {
            for dep in deps {
                let canonical = if upstream.contains_key(dep.as_str()) {
                    dep
                } else {
                    aliases.get(dep).copied().unwrap_or(dep)
                };
                reverse.entry(canonical).or_default().insert(*name);
            }
        }
        for name in report.rejected_hooks.keys() {
            let dependents = dependent_roots(name, &reverse)
                .into_iter()
                .map(str::to_owned)
                .collect();
            report.affected_dependents.insert(name.clone(), dependents);
        }

        let downloader =
            zb_io::network::download::StreamingDownloader::default().with_bottle_limits();
        for (name, reviewed) in &pins.entries {
            let mut changes = BTreeMap::new();
            let Some(current) = upstream.get(name.as_str()) else {
                changes.insert(
                    "formula".into(),
                    Change {
                        reviewed: json!(name),
                        upstream: Value::Null,
                    },
                );
                report.pin_drift.insert(name.clone(), changes);
                continue;
            };
            for field in [
                "ruby_source_path",
                "ruby_source_checksum",
                "post_install_defined",
                "post_install_steps",
                "disabled",
                "revision",
                "version_scheme",
                "versions",
                "dependencies",
                "build_dependencies",
                "uses_from_macos",
                "requirements",
                "variations",
                "keg_only",
                "keg_only_reason",
                "service",
                "aliases",
                "oldnames",
            ] {
                let reviewed = review_value(reviewed, field);
                let upstream = review_value(current, field);
                if reviewed != upstream {
                    changes.insert(field.into(), Change { reviewed, upstream });
                }
            }
            let current = *current;
            let current_formula = core_formula(current);
            let current_bottle = current_formula
                .and_then(|formula| policy::core_bottle(&formula).map(|bottle| (formula, bottle)));
            let reviewed_formula = parse_metadata(reviewed.clone())?.formula;
            let reviewed_bottle = policy::core_bottle(&reviewed_formula)?;
            match current_bottle {
                Ok((current_formula, bottle)) if bottle != reviewed_bottle => {
                    changes.insert(
                        "bottle".into(),
                        Change {
                            reviewed: bottle_value(&reviewed_bottle),
                            upstream: bottle_value(&bottle),
                        },
                    );
                    if let Some(scripts) = reviewed["irnbru_reviewed_scripts"].as_object() {
                        let result =
                            bottle_scripts(&downloader, &current_formula, &bottle, scripts.keys())
                                .await;
                        match result {
                            Ok(values) => {
                                let paths: Vec<_> = scripts
                                    .iter()
                                    .filter(|(path, digest)| {
                                        &script_digest(values[*path].as_deref()) != *digest
                                    })
                                    .map(|(path, _)| path)
                                    .collect();
                                if !paths.is_empty() {
                                    let previous = bottle_scripts(
                                        &downloader,
                                        &reviewed_formula,
                                        &reviewed_bottle,
                                        paths.iter().copied(),
                                    )
                                    .await;
                                    for path in paths {
                                        let expected = &scripts[path];
                                        let before = previous
                                            .as_ref()
                                            .ok()
                                            .and_then(|values| values[path].as_deref())
                                            .filter(|bytes| {
                                                &script_digest(Some(bytes)) == expected
                                            });
                                        let after = values[path].as_deref();
                                        changes.insert(
                                            format!("bottle script {path}"),
                                            Change {
                                                reviewed: script_value(expected.clone(), before),
                                                upstream: script_value(script_digest(after), after),
                                            },
                                        );
                                    }
                                }
                            }
                            Err(error) => {
                                changes.insert(
                                    "bottle script inspection".into(),
                                    Change {
                                        reviewed: Value::Null,
                                        upstream: json!(error.to_string()),
                                    },
                                );
                            }
                        }
                    }
                }
                Err(error) => {
                    changes.insert(
                        "bottle".into(),
                        Change {
                            reviewed: bottle_value(&reviewed_bottle),
                            upstream: json!(error),
                        },
                    );
                }
                Ok(_) => {}
            }
            if !changes.is_empty() {
                changes.insert(
                    "catalog revisions".into(),
                    Change {
                        reviewed: reviewed["tap_git_head"].clone(),
                        upstream: current["tap_git_head"].clone(),
                    },
                );
                report.pin_drift.insert(name.clone(), changes);
            }
        }
        report.supported_hooks.sort();
        report.newly_rejected.sort();
        Ok(report)
    }
}

fn bottle_value(bottle: &SelectedBottle) -> Value {
    json!({"tag": bottle.tag, "sha256": bottle.sha256, "url": bottle.url, "cellar": bottle.cellar})
}

fn script_digest(bytes: Option<&[u8]>) -> Value {
    json!(bytes.map(crate::preparation::hash))
}

fn script_value(digest: Value, bytes: Option<&[u8]>) -> Value {
    let contents = bytes
        .filter(|bytes| bytes.len() <= 64 * 1024)
        .and_then(|bytes| std::str::from_utf8(bytes).ok());
    json!({"sha256": digest, "utf8": contents})
}

async fn bottle_scripts(
    downloader: &zb_io::network::download::StreamingDownloader,
    formula: &Formula,
    bottle: &SelectedBottle,
    paths: impl Iterator<Item = &String>,
) -> crate::Result<BTreeMap<String, Option<Vec<u8>>>> {
    let directory = tempfile::tempdir()?;
    let extracted = downloader
        .extract(
            &bottle.url,
            &bottle.sha256,
            &formula.name,
            Arc::new(|_| {}),
            directory.path(),
        )
        .await?;
    let root = extracted
        .path()
        .canonicalize()?
        .join(&formula.name)
        .join(formula.effective_version());
    let mut values = BTreeMap::new();
    for relative in paths {
        let path = root.join(relative);
        let content = if path.canonicalize().is_ok_and(|canonical| canonical == path)
            && path
                .metadata()
                .is_ok_and(|info| info.is_file() && info.len() <= 1024 * 1024)
        {
            Some(std::fs::read(&path)?)
        } else {
            None
        };
        values.insert(relative.clone(), content);
    }
    Ok(values)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sparse_pins_ignore_linux_overrides_but_detect_macos_changes() {
        let pin = json!({});
        let mut upstream = json!({
            "aliases": [], "keg_only": false,
            "variations": {"arm64_linux": {"dependencies": ["glibc"]}, "x86_64_linux": {}}
        });
        for field in ["aliases", "keg_only", "variations"] {
            assert_eq!(review_value(&pin, field), review_value(&upstream, field));
        }
        upstream["aliases"] = json!(["new-alias"]);
        upstream["keg_only"] = json!(true);
        upstream["variations"]["arm64_tahoe"] = json!({"dependencies": ["libpng"]});
        for field in ["aliases", "keg_only", "variations"] {
            assert_ne!(review_value(&pin, field), review_value(&upstream, field));
        }
    }

    #[test]
    fn every_reviewed_recipe_passes_preflight() {
        for name in core_pins::fixture().entries.keys() {
            let mut package = core_pins::fixture().find(name).unwrap().unwrap();
            crate::preparation::validate_package(&mut package)
                .unwrap_or_else(|error| panic!("{name}: {error}"));
        }
    }

    #[tokio::test]
    async fn coverage_checks_each_target_including_versioned_and_hookless_repairs() {
        let pinned = core_pins::fixture().entries["gcc"].clone();
        let mut variant = pinned.clone();
        variant["name"] = json!("gcc@999");
        let mut repair = pinned.clone();
        repair["name"] = json!("bazel@999");
        repair["post_install_steps"] = json!([]);
        let mut generic = repair.clone();
        generic["name"] = json!("generic");
        generic["post_install_steps"] =
            json!([{"type":"mkdir_p", "path":{"base":"etc","path":"sample"}}]);
        let mut skipped = core_pins::fixture().entries["gsettings-desktop-schemas"].clone();
        skipped["name"] = json!("example-schemas");
        let mut snapshot = tempfile::NamedTempFile::new().unwrap();
        serde_json::to_writer(
            &mut snapshot,
            &json!([pinned, variant, repair, generic, skipped]),
        )
        .unwrap();
        let mut report = Catalog::new()
            .unwrap()
            .check_core_post_install(Some(snapshot.path()), Path::new("preparation/core-post-install/pins.json"))
            .await
            .unwrap();
        assert!(report.rejected_hooks.is_empty());
        assert_eq!(
            report
                .missing_pins
                .keys()
                .map(String::as_str)
                .collect::<Vec<_>>(),
            ["bazel@999", "example-schemas", "gcc@999"]
        );
        assert_eq!(
            report.missing_pins["gcc@999"].target,
            core_pins::fixture().find("gcc")
                .unwrap()
                .unwrap()
                .archive()
                .unwrap()
                .tag
        );
        // The fixture intentionally omits the rest of the upstream catalog.
        report.pin_drift.clear();
        assert!(report.has_changes());
        report.missing_pins.clear();
        assert!(!report.has_changes());
    }

    #[test]
    fn detects_script_exemption_even_when_preflight_keeps_the_original_steps() {
        let mut package = core_pins::fixture().find("ca-certificates").unwrap().unwrap();
        crate::preparation::validate_package(&mut package).unwrap();
        assert_eq!(custom_recipe(&package), Some("reviewed script exemption"));
    }

    #[tokio::test]
    async fn audits_new_hooks_and_transitive_dependency_users_and_reports_pin_recipe_drift() {
        let mut upstream = core_pins::fixture().entries["ca-certificates"].clone();
        upstream["post_install_steps"] = json!([]);
        let mut rejected = upstream.clone();
        rejected["name"] = "bad-example".into();
        rejected["aliases"] = json!(["bad-example-alias"]);
        rejected["post_install_steps"] = json!([{ "type": "new-upstream-operation" }]);
        rejected["post_install_defined"] = true.into();
        let mut parent = upstream.clone();
        parent["name"] = "parent-example".into();
        parent["dependencies"] = json!(["bad-example-alias"]);
        let mut root = upstream.clone();
        root["name"] = "root-example".into();
        root["dependencies"] = json!(["parent-example"]);
        let mut snapshot = tempfile::NamedTempFile::new().unwrap();
        serde_json::to_writer(&mut snapshot, &json!([upstream, rejected, parent, root])).unwrap();
        let report = Catalog::new()
            .unwrap()
            .check_core_post_install(Some(snapshot.path()), Path::new("preparation/core-post-install/pins.json"))
            .await
            .unwrap();
        assert_eq!(report.newly_rejected, ["bad-example"]);
        let artifact = serde_json::to_value(&report).unwrap();
        assert_eq!(
            artifact["rejected_hooks"]["bad-example"]["recipe"],
            rejected["post_install_steps"]
        );
        assert_eq!(
            artifact["pin_drift"]["ca-certificates"]["post_install_steps"]["upstream"],
            json!([])
        );
        assert_eq!(
            artifact["pin_drift"]["ca-certificates"]["post_install_steps"]["reviewed"],
            core_pins::fixture().entries["ca-certificates"]["post_install_steps"]
        );
        assert_eq!(
            report.affected_dependents["bad-example"],
            BTreeSet::from(["parent-example".into(), "root-example".into()])
        );
        assert!(report.pin_drift["ca-certificates"].contains_key("post_install_steps"));
        assert!(report.has_changes());
    }
}
