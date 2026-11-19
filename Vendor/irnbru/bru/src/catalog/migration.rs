//! Read-only onboarding preflight. The installer resolves and reviews the actual install again.
use super::*;
use futures::stream;

impl Catalog {
    pub async fn migration_failures(
        &self,
        roots: &[String],
    ) -> Result<BTreeMap<String, String>, String> {
        if roots.is_empty() || roots.len() > 32 {
            return Err("Check between 1 and 32 selected packages at a time.".into());
        }
        let mut pending: BTreeSet<_> = roots.iter().cloned().collect();
        let mut formulas = BTreeMap::new();
        let mut failures = BTreeMap::new();
        while !pending.is_empty() {
            if formulas.len() + failures.len() + pending.len() > 2048 {
                return Err(
                    "Package resolution exceeds 2048 packages including dependencies.".into(),
                );
            }
            let mut requests = stream::iter(std::mem::take(&mut pending))
                .map(|name| async move {
                    policy::core_name(&name)?;
                    // Transport errors abort the check. Only package-specific rejections
                    // belong in the list that the user can deselect.
                    let bytes = self
                        .text(
                            &format!("{}/{name}.json", self.base_url),
                            MAX_METADATA_BYTES,
                        )
                        .await?;
                    let result = migration_formula(&name, bytes.as_deref());
                    Ok::<_, String>((name, result))
                })
                .buffer_unordered(CONCURRENCY);
            while let Some(result) = requests.next().await {
                let (name, package) = result?;
                match package {
                    Ok(formula) => {
                        pending.extend(formula.runtime_dependencies());
                        formulas.insert(name, formula);
                    }
                    Err(reason) => {
                        failures.insert(name, reason);
                    }
                }
            }
            pending.retain(|name| !formulas.contains_key(name) && !failures.contains_key(name));
        }

        let mut report = BTreeMap::new();
        for root in roots {
            if let Some(reason) = failures.get(root) {
                report.insert(root.clone(), reason.clone());
                continue;
            }
            match zb_core::resolve_closure(std::slice::from_ref(root), &formulas) {
                Err(error) => {
                    report.insert(root.clone(), error.to_string());
                }
                Ok(order) => {
                    let mut reasons = BTreeSet::new();
                    for name in order {
                        for dep in formulas[&name].runtime_dependencies() {
                            if let Some(reason) = failures.get(&dep) {
                                let detail = if reason.starts_with(&format!("{dep}:")) {
                                    reason.clone()
                                } else {
                                    format!("{dep}: {reason}")
                                };
                                reasons.insert(detail);
                            }
                        }
                    }
                    if !reasons.is_empty() {
                        report.insert(
                            root.clone(),
                            reasons.into_iter().collect::<Vec<_>>().join("\n"),
                        );
                    }
                }
            }
        }
        Ok(report)
    }
}

fn migration_formula(name: &str, metadata: Option<&str>) -> Result<Formula, String> {
    if matches!(name, "bru" | "gh" | "awscli" | "aws-cli") {
        return Err("managed separately by IrnBru".into());
    }
    let mut package = parse(metadata.ok_or("formula unavailable")?.as_bytes())?;
    if package.formula.name != name {
        return Err(format!("formula is published as {}", package.formula.name));
    }
    policy::core_bottle(&package.formula)?;
    crate::preparation::validate_package(&mut package).map_err(|e| e.to_string())?;
    Ok(package.formula)
}
