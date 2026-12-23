//! Read-only diagnostics for package-specific resolution failures.
use super::*;
use futures::stream;

impl Catalog {
    pub async fn migration_failures(
        &self,
        roots: &[String],
    ) -> Result<BTreeMap<String, String>, String> {
        self.resolution_failures(roots, &BTreeMap::new()).await
    }

    pub(crate) async fn resolution_failures(
        &self, roots: &[String], installed: &BTreeMap<String, String>,
    ) -> Result<BTreeMap<String, String>, String> {
        if roots.is_empty() || roots.len() > 2048 {
            return Err("Check between 1 and 2048 selected packages at a time.".into());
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
                    let source = installed.get(&name).map(String::as_str);
                    let formula = if source == Some("homebrew/cask") {
                        Ok(None)
                    } else if let Some(package) = self.pins.get(self).await?.find(&name)? {
                        Ok(Some(package.metadata))
                    } else {
                        self.text(&format!("{}/{name}.json", self.base_url), MAX_METADATA_BYTES).await?
                            .map(|text| serde_json::from_str(&text).map_err(|error| error.to_string()))
                            .transpose()
                    };
                    let result = match formula {
                        Ok(None) if roots.contains(&name) && source != Some("homebrew/core") => {
                            match self.cask_metadata(&name).await? {
                                Some(data) => cask::host_platform().and_then(|platform|
                                    cask::parse(&name, data, platform)).map(|p| p.formula),
                                None => Err("formula unavailable".into()),
                            }
                        }
                        Ok(None) => Err("formula unavailable".into()),
                        Ok(Some(metadata)) => self.pins.get(self).await?.resolve(metadata)
                            .and_then(|package| migration_formula(&name, package)),
                        Err(reason) => Err(reason),
                    };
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

fn migration_formula(name: &str, mut package: Package) -> Result<Formula, String> {
    if matches!(name, "bru" | "gh" | "awscli") {
        return Err("managed separately by IrnBru".into());
    }
    if package.formula.name != name {
        return Err(format!("formula is published as {}", package.formula.name));
    }
    policy::core_bottle(&package.formula)?;
    crate::preparation::validate_package(&mut package).map_err(|e| e.to_string())?;
    Ok(package.formula)
}
