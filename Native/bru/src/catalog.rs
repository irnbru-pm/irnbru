use crate::policy;
pub(crate) mod cask;
use futures::{StreamExt, stream::FuturesUnordered};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::time::Duration;
use zb_core::Formula;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PackageSource {
    Homebrew,
    Isotope,
    Formula(zb_core::SelectedBottle),
    Cask(cask::BinaryCask),
}

#[derive(Clone, Debug)]
pub struct Package {
    pub formula: Formula,
    pub metadata: Value,
    pub source: PackageSource,
    pub(crate) reviewed_core_pin: bool,
}

impl Package {
    #[cfg(feature = "integrated")]
    pub(crate) fn has_reviewed_core_pin(&self) -> bool {
        self.reviewed_core_pin
    }

    pub fn archive(&self) -> Result<zb_core::SelectedBottle, String> {
        match &self.source {
            PackageSource::Formula(archive) => Ok(archive.clone()),
            PackageSource::Cask(cask) => Ok(cask.archive.clone()),
            #[cfg(feature = "integrated")]
            PackageSource::Homebrew if matches!(self.formula.name.as_str(), "mise" | "uv") => vendors::archive(self),
            _ => policy::core_bottle(&self.formula),
        }
    }
}

fn executable_providers(command: &str, index: &str) -> Vec<String> {
    let mut providers = BTreeSet::new();
    for line in index.lines() {
        let Some((formula, executables)) = line.split_once(':') else {
            continue;
        };
        let name = formula.split('(').next().unwrap_or(formula);
        if name.len() <= 128
            && policy::core_name(name).is_ok()
            && executables.split_whitespace().any(|exe| exe == command)
        {
            providers.insert(name.to_owned());
        }
    }
    providers.into_iter().take(5).collect()
}

const CONCURRENCY: usize = 8;
const MAX_METADATA_BYTES: usize = 2 * 1024 * 1024;

#[cfg(feature = "integrated")]
mod migration;

mod tap_head;
mod core_pins;
#[cfg(feature = "integrated")]
mod vendors;
#[cfg(feature = "integrated")]
pub(crate) fn reviewed_uv_version() -> Result<String, String> {
    Ok(core_pins::Pins::current().get()?.vendor("uv")?.formula.effective_version())
}
pub use core_pins::{receive_catalog, use_checkout_catalog};
#[cfg(feature = "integrated")]
mod core_post_install;

pub struct Catalog {
    pub(crate) dynamic: BTreeMap<String, Package>,
    pins: core_pins::Pins,
    client: reqwest::Client,
    base_url: String,
    freshness_base_url: String,
}

impl Catalog {
    #[cfg(test)]
    pub(crate) fn for_update_test(base_url: String) -> Self {
        Self {
            pins: core_pins::Pins::fixture(),
            dynamic: BTreeMap::new(),
            client: reqwest::Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .unwrap(),
            freshness_base_url: format!("{base_url}/brew"),
            base_url,
        }
    }

    pub fn new() -> Result<Self, String> {
        let client = reqwest::Client::builder()
            .user_agent("IrnBru")
            .https_only(true)
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .pool_max_idle_per_host(CONCURRENCY)
            .build()
            .map_err(|e| e.to_string())?;
        Ok(Self {
            client,
            pins: core_pins::Pins::current(),
            dynamic: BTreeMap::new(),
            freshness_base_url: "https://pkg.so/brew".into(),
            base_url: "https://formulae.brew.sh/api/formula".into(),
        })
    }

    // Update discovery honors reviewed pins. For other formulae it can report
    // disabled releases or new hooks without making them eligible for installation.
    pub async fn fetch_for_update(&self, name: &str) -> Result<Package, String> {
        policy::core_name(name)?;
        #[cfg(feature = "integrated")]
        if matches!(name, "mise" | "uv") { return self.pins.get()?.vendor(name); }
        if let Some(package) = self.pins.get()?.find(name)? {
            return Ok(package);
        }
        let metadata = self
            .json(
                &format!("{}/{name}.json", self.base_url),
                MAX_METADATA_BYTES,
            )
            .await?
            .ok_or("formula no longer found in Homebrew")?;
        if metadata["tap"] != "homebrew/core" || metadata["name"] != name {
            return Err("unexpected Homebrew formula identity".into());
        }
        let formula: Formula =
            serde_json::from_value(metadata.clone()).map_err(|e| e.to_string())?;
        component(&formula.effective_version())?;
        Ok(Package {
            formula,
            metadata,
            reviewed_core_pin: false,
            source: PackageSource::Homebrew,
        })
    }

    #[cfg(feature = "integrated")]
    pub async fn version_date(&self, name: &str, version: &str) -> Option<String> {
        // pkg.so tracks Homebrew publication separately from its own crawl date.
        let url = format!("{}/{name}.json", self.freshness_base_url);
        let page = tokio::time::timeout(Duration::from_secs(3), self.json(&url, MAX_METADATA_BYTES))
            .await.ok()?.ok()??;
        let release = &page["data"]["versionFreshness"]["packageManager"];
        if release["version"].as_str()? != version { return None; }
        release["updatedAt"].as_str().map(str::to_owned)
    }

    async fn cask_metadata(&self, name: &str) -> Result<Option<Value>, String> {
        policy::core_name(name)?;
        let url = format!("{}/cask/{name}.json", self.base_url.trim_end_matches("/formula"));
        self.json(&url, MAX_METADATA_BYTES).await
    }

    pub async fn cask_for_update(&self, name: &str) -> Result<(String, Value), String> {
        let data = self.cask_metadata(name).await?.ok_or("installed cask is unavailable")?;
        let metadata = cask::platform_metadata(name, data, cask::host_platform()?)?;
        let version = metadata["version"].as_str().ok_or("missing cask version")?;
        component(version)?;
        Ok((version.to_owned(), metadata))
    }

    pub async fn find_cask(&self, name: &str) -> Result<Option<Package>, String> {
        self.cask_metadata(name).await?.map(|data|
            cask::parse(name, data, cask::host_platform()?)
        ).transpose()
    }

    pub async fn fetch(&self, name: &str) -> Result<Package, String> {
        match self
            .find(name)
            .await
            .map_err(|e| format!("cannot fetch {name}: {e}"))?
        {
            Some(package) => Ok(package),
            None => Err(self.missing_formula(name).await),
        }
    }

    async fn missing_formula(&self, name: &str) -> String {
        let url = format!(
            "{}/internal/executables.txt",
            self.base_url.trim_end_matches("/formula")
        );
        let providers = self
            .text(&url, 8 * 1024 * 1024)
            .await
            .ok()
            .flatten()
            .map(|index| executable_providers(name, &index))
            .unwrap_or_default();
        if providers.is_empty() {
            "No such formula.".into()
        } else {
            format!("No such formula. Did you mean: {}", providers.join(", "))
        }
    }

    /// Only a 404 permits discovery fallback; network and policy failures stay errors.
    pub async fn find(&self, name: &str) -> Result<Option<Package>, String> {
        if let Some(package) = self.dynamic.get(name) {return Ok(Some(package.clone()))}
        if crate::tap::homebrew::qualified(name).is_some() {return Err("qualified formula requires its isolated runner".into())}
        policy::core_name(name)?;
        #[cfg(feature = "integrated")]
        if matches!(name, "mise" | "uv") { return self.pins.get()?.vendor(name).map(Some); }
        if cfg!(feature = "integrated") && name == "gh" {
            return gh_isotope().map(Some);
        }
        let pins = self.pins.get()?;
        if let Some(package) = pins.find(name)? {
            return Ok(Some(package));
        }
        let package = self
            .json(
                &format!("{}/{name}.json", self.base_url),
                MAX_METADATA_BYTES,
            )
            .await?
            .map(|metadata| pins.resolve(metadata))
            .transpose()?;
        if cfg!(feature = "integrated") && package.as_ref().is_some_and(|p| p.formula.name == "gh")
        {
            return gh_isotope().map(Some);
        }
        Ok(package)
    }

    pub async fn search(&self, query: &str) -> Result<Vec<String>, String> {
        let metadata = self
            .json(&format!("{}.json", self.base_url), 64 * 1024 * 1024)
            .await?
            .ok_or("formula index not found")?;
        let entries = metadata.as_array().ok_or("invalid formula index")?;
        let names: Vec<String> = entries
            .iter()
            .filter_map(|entry| entry["name"].as_str())
            .filter(|name| policy::core_name(name).is_ok())
            .map(str::to_owned)
            .collect();
        let mut matches: Vec<_> = names
            .iter()
            .filter(|name| name.contains(query))
            .cloned()
            .collect();
        matches.sort();
        matches.truncate(10);
        if matches.is_empty() {
            matches = zb_io::network::suggest::rank_formula_suggestions(query, &names, 10);
        }
        Ok(matches)
    }

    pub(crate) async fn json(&self, url: &str, limit: usize) -> Result<Option<Value>, String> {
        self.text(url, limit)
            .await?
            .map(|text| serde_json::from_str(&text).map_err(|e| e.to_string()))
            .transpose()
    }
    pub(crate) async fn text(&self, url: &str, limit: usize) -> Result<Option<String>, String> {
        crate::cancel::until(async {
            let response = self
                .client
                .get(url)
                .send()
                .await
                .map_err(|e| e.to_string())?;
            Self::bounded_text(response, url, limit).await
        })
        .await
        .map_err(|e| e.to_string())?
    }

    async fn bounded_text(mut response: reqwest::Response, url: &str, limit: usize) -> Result<Option<String>, String> {
        if response.status() == reqwest::StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if !response.status().is_success() {
            return Err(format!("HTTP {} fetching {url}", response.status()));
        }
        if response.content_length().is_some_and(|n| n > limit as u64) {
            return Err(format!("metadata exceeds {} MiB", limit / (1024 * 1024)));
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            if chunk.len() > limit - bytes.len() {
                return Err(format!("metadata exceeds {} MiB", limit / (1024 * 1024)));
            }
            bytes.extend_from_slice(&chunk);
        }
        String::from_utf8(bytes)
            .map(Some)
            .map_err(|e| e.to_string())
    }

    pub async fn fetch_all(&self, names: &[String]) -> Result<BTreeMap<String, Package>, String> {
        self.collect(names, false, 2048, &BTreeMap::new(), None).await
    }

    async fn collect(
        &self,
        names: &[String],
        dependencies: bool,
        limit: usize,
        installed: &BTreeMap<String, String>,
        mut failures: Option<&mut BTreeMap<String, String>>,
    ) -> Result<BTreeMap<String, Package>, String> {
        let mut pending: VecDeque<_> = names.iter().cloned().collect();
        let mut scheduled = BTreeSet::new();
        let mut running = FuturesUnordered::new();
        let mut packages = BTreeMap::new();
        loop {
            while running.len() < CONCURRENCY {
                let Some(name) = pending.pop_front() else {
                    break;
                };
                if !scheduled.insert(name.clone()) {
                    continue;
                }
                if scheduled.len() > limit {
                    return Err(format!("Package resolution exceeds the limit of {limit} packages including dependencies."));
                }
                running.push(async move {
                    let result: Result<Package, String> = async {
                        let root = names.contains(&name);
                        Ok(match installed.get(&name).map(String::as_str) {
                            Some("homebrew/cask") if root => self.find_cask(&name).await?.ok_or("installed cask is unavailable")?,
                            Some("homebrew/cask") => return Err(format!("{name}: formula dependency requires a formula")),
                            None if root && dependencies => match self.find(&name).await? {
                                Some(p) => p,
                                None => match self.find_cask(&name).await? {
                                    Some(p) => p,
                                    None => return Err(self.missing_formula(&name).await),
                                },
                            },
                            _ => self.fetch(&name).await?,
                        })
                    }.await;
                    (name, result)
                });
            }
            let Some(result) = running.next().await else {
                break;
            };
            let (name, result) = result;
            let package = match result {
                Ok(package) => package,
                Err(error) => {
                    let Some(report) = failures.as_deref_mut() else { return Err(error); };
                    report.insert(name, error);
                    continue;
                }
            };
            if let Some(report) = failures.as_deref_mut()
                && package.formula.name != name
            {
                report.insert(name, format!("formula is published as {}", package.formula.name));
                continue;
            }
            if dependencies {
                pending.extend(package.formula.runtime_dependencies());
            }
            packages.insert(name, package);
        }
        Ok(packages)
    }

    pub async fn resolve(&self, names: &[String]) -> Result<Vec<Package>, String> {
        self.resolve_installed(names, &BTreeMap::new()).await
    }

    pub async fn resolve_installed(&self, names: &[String], installed: &BTreeMap<String,String>) -> Result<Vec<Package>, String> {
        // Keep the privileged installer's BottlePlan.maximumResolvedPackages in sync.
        let packages = self.collect(names, true, 2048, installed, None).await?;
        let order = Self::order(names, &packages)?;
        Self::ordered_packages(order, packages)
    }

    /// Attribute missing metadata and rejected nodes using the same graph that
    /// will be reviewed. Never look a pinned tap up again as a core formula.
    #[cfg(feature = "integrated")]
    pub(crate) async fn batch_inputs(
        &self, names: &[String], installed: &BTreeMap<String, String>, tools: bool,
    ) -> Result<(Vec<Package>, BTreeMap<String, String>), String> {
        let mut failures = BTreeMap::new();
        let packages = self.collect(names, true, 2048, installed, Some(&mut failures)).await?;
        if failures.is_empty() {
            // A cycle or an invalid dependency source can involve several roots.
            match Self::order(names, &packages) {
                Ok(order) => {
                    let mut ordered = Self::ordered_packages(order, packages)?;
                    for package in &mut ordered {
                        let result = if tools && package.source != PackageSource::Homebrew {
                            Err("build tools require verified core bottles".into())
                        } else {
                            crate::preparation::validate_package(package)
                        };
                        if let Err(error) = result {
                            failures.insert(package.formula.name.clone(), error.to_string());
                        }
                    }
                    return Ok((ordered, failures));
                }
                Err(error) => {
                    for root in names {
                        let mut subset = BTreeMap::new();
                        let mut pending = vec![root.clone()];
                        while let Some(name) = pending.pop() {
                            if subset.contains_key(&name) { continue; }
                            if let Some(package) = packages.get(&name) {
                                pending.extend(package.formula.runtime_dependencies());
                                subset.insert(name, package.clone());
                            }
                        }
                        if let Err(reason) = Self::order(std::slice::from_ref(root), &subset) {
                            failures.insert(root.clone(), reason);
                        }
                    }
                    if failures.is_empty() { return Err(error); }
                }
            }
        }
        Ok((packages.into_values().collect(), failures))
    }

    fn order(names: &[String], packages: &BTreeMap<String, Package>) -> Result<Vec<String>, String> {
        for package in packages.values() {
            if package.source == PackageSource::Homebrew {
                package.archive()?;
            }
            for dep in package.formula.runtime_dependencies() {
                let source = packages.get(&dep).map(|p| &p.source);
                if matches!(package.source, PackageSource::Formula(_)) && !matches!(source, Some(PackageSource::Homebrew | PackageSource::Formula(_))) {
                    return Err(format!("{dep}: sandboxed formula dependencies must be core bottles or sandboxed formulae"));
                }
                if matches!(source, Some(PackageSource::Cask(_))) {
                    return Err(format!("{dep}: casks cannot satisfy formula dependencies"));
                }
            }
        }
        let formulas = packages
            .iter()
            .map(|(n, p)| (n.clone(), p.formula.clone()))
            .collect();
        zb_core::resolve_closure(names, &formulas).map_err(|e| e.to_string())
    }

    fn ordered_packages(order: Vec<String>, mut packages: BTreeMap<String, Package>) -> Result<Vec<Package>, String> {
        let mut result = Vec::new();
        let mut seen = BTreeSet::new();
        for name in order {
            let package = packages
                .remove(&name)
                .ok_or("incomplete dependency graph")?;
            if seen.insert(package.formula.name.clone()) {
                result.push(package);
            }
        }
        Ok(result)
    }
}

// This is a source-selection node, not a bottle or an installable artifact receipt.
fn gh_isotope() -> Result<Package, String> {
    let formula = serde_json::from_value(serde_json::json!({
        "name": "gh", "versions": {"stable": "managed"}, "dependencies": [],
        "bottle": {"stable": {"files": {}}}
    }))
    .map_err(|e| e.to_string())?;
    Ok(Package {
        formula,
        metadata: Value::Null,
        reviewed_core_pin: false,
        source: PackageSource::Isotope,
    })
}

pub fn parse(bytes: &[u8]) -> Result<Package, String> {
    parse_metadata(serde_json::from_slice(bytes).map_err(|e| e.to_string())?)
}

// A universal bottle can still declare an OS-specific runtime requirement.
fn requires_linux(metadata: &Value) -> bool {
    cfg!(target_os = "macos") && metadata["requirements"].as_array().is_some_and(|requirements| {
        requirements.iter().any(|r| {
            r["name"] == "linux"
                && r["contexts"].as_array().is_some_and(Vec::is_empty)
                && r["specs"].as_array().is_some_and(|specs| specs.iter().any(|s| s == "stable"))
        })
    })
}

fn parse_metadata(metadata: Value) -> Result<Package, String> {
    if metadata["tap"] != "homebrew/core" {
        return Err("metadata is not from homebrew/core".into());
    }
    if metadata["post_install_defined"] == true {
        return Err("legacy Ruby hooks are unsupported".into());
    }
    if metadata["disabled"] == true {
        return Err("formula is disabled upstream".into());
    }
    if requires_linux(&metadata) {
        return Err("formula requires Linux".into());
    }
    let formula = core_formula(&metadata)?;
    policy::core_name(&formula.name)?;
    component(&formula.effective_version())?;
    for name in formula.runtime_dependencies().iter().chain(&formula.aliases).chain(&formula.oldnames) {
        policy::core_name(name)?;
    }
    Ok(Package {
        formula,
        metadata,
        reviewed_core_pin: false,
        source: PackageSource::Homebrew,
    })
}

fn core_formula(metadata: &Value) -> Result<Formula, String> {
    let mut formula: Formula = serde::Deserialize::deserialize(metadata).map_err(|e| e.to_string())?;
    // Keep in sync with managedDependencies in PackageBatch.swift. These
    // commands go through the managed release review, outside the keg graph.
    #[cfg(feature = "integrated")]
    match formula.name.as_str() {
        "sapling" | "sugarjar" => formula.dependencies.retain(|dep| dep != "gh"),
        "iamy" | "rosa-cli" => formula.dependencies.retain(|dep| dep != "awscli"),
        _ => {}
    }
    if formula.name == "openvino" {
        // The bottled virtualenv uses the same interpreter as the build.
        for python in &formula.build_dependencies {
            if python.strip_prefix("python@").is_some_and(|version| {
                version.split_once('.').is_some_and(|(major, minor)| {
                    [major, minor].into_iter().all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
                })
            }) && !formula.dependencies.contains(python) {
                formula.dependencies.push(python.clone());
            }
        }
    }
    Ok(formula)
}

pub use bru_types::component;

#[cfg(test)]
#[test]
fn openvino_includes_the_bottled_virtualenv_interpreter() {
    let metadata = serde_json::json!({
        "name": "openvino", "tap": "homebrew/core", "versions": {"stable": "2026.5.0"},
        "bottle": {"stable": {"files": {}}},
        "dependencies": ["numpy"], "build_dependencies": ["cmake", "python@3.15"]
    });
    let package = parse(&serde_json::to_vec(&metadata).unwrap()).unwrap();
    assert_eq!(package.formula.runtime_dependencies(), ["numpy", "python@3.15"]);
    assert_eq!(package.metadata, metadata);
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};

    fn formula(name: &str, dependencies: &[&str]) -> Value {
        let sha = "a".repeat(64);
        json!({"name":name,"tap":"homebrew/core","versions":{"stable":"1"},
            "dependencies":dependencies,"bottle":{"stable":{"files":{"all":{
                "cellar":":any_skip_relocation","sha256":sha,
                "url":format!("https://ghcr.io/v2/homebrew/core/{name}/blobs/sha256:{sha}")}}}}})
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn universal_bottles_still_honor_linux_requirements() {
        let mut input = formula("portable", &[]);
        input["requirements"] = json!([{"name":"linux","contexts":[],"specs":["stable"]}]);
        assert_eq!(parse_metadata(input.clone()).unwrap_err(), "formula requires Linux");
        input["requirements"][0]["contexts"] = json!(["build"]);
        assert!(parse_metadata(input).is_ok());
    }

    #[cfg(feature = "integrated")]
    #[test]
    fn only_reviewed_clients_use_the_helpers_managed_dependencies() {
        for (name, tool) in [
            ("sapling", "gh"), ("sugarjar", "gh"), ("iamy", "awscli"), ("rosa-cli", "awscli"),
        ] {
            let package = parse_metadata(formula(name, &[tool, "ruby"])).unwrap();
            assert_eq!(package.formula.runtime_dependencies(), ["ruby"]);
            assert_eq!(package.metadata["dependencies"], json!([tool, "ruby"]));
        }
        assert_eq!(parse_metadata(formula("other", &["gh"])).unwrap().formula.runtime_dependencies(), ["gh"]);
    }

    fn local(server: &MockServer) -> Catalog {
        Catalog {
            pins: core_pins::Pins::fixture(),
            dynamic: BTreeMap::new(),
            client: reqwest::Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .unwrap(),
            freshness_base_url: format!("{}/brew", server.uri()),
            base_url: server.uri(),
        }
    }

    #[cfg(feature = "integrated")]
    #[tokio::test]
    async fn batch_resolution_attributes_failures_without_fetching_taps_as_core() {
        let server = MockServer::start().await;
        let mut catalog = local(&server);
        let tap = "formula.user.tools.tool";
        let mut tool = parse_metadata(formula(tap, &["shared"])).unwrap();
        tool.source = PackageSource::Formula(tool.archive().unwrap());
        catalog.dynamic.insert(tap.into(), tool);
        for (name, deps) in [("consumer", vec!["shared"]), ("independent", vec![])] {
            Mock::given(path(format!("/{name}.json")))
                .respond_with(ResponseTemplate::new(200).set_body_json(formula(name, &deps)))
                .expect(1).mount(&server).await;
        }
        Mock::given(path("/shared.json")).respond_with(ResponseTemplate::new(404)).expect(1).mount(&server).await;
        let tmp = tempfile::tempdir().unwrap();
        let roots = [tap, "consumer", "independent"].map(String::from);
        let error = crate::preparation::prepare_using(&catalog, &roots, &BTreeMap::new(),
            &BTreeMap::new(), &tmp.path().join("out"), &mut Default::default()).await.unwrap_err();
        assert_eq!(error.to_string().lines().next().unwrap(), format!("Affected packages: {tap}, consumer"));
    }

    #[cfg(feature = "integrated")]
    #[tokio::test]
    async fn unavailable_build_tool_blocks_only_its_tap_consumers() {
        let server = MockServer::start().await;
        let mut catalog = local(&server);
        let tap = "formula.user.tools.tool";
        let mut tool = parse_metadata(formula(tap, &[])).unwrap();
        tool.source = PackageSource::Formula(tool.archive().unwrap());
        tool.metadata["build_dependencies"] = json!(["compiler"]);
        catalog.dynamic.insert(tap.into(), tool);
        for (name, deps) in [("compiler", vec!["broken"]), ("independent", vec![])] {
            Mock::given(path(format!("/{name}.json")))
                .respond_with(ResponseTemplate::new(200).set_body_json(formula(name, &deps)))
                .expect(1).mount(&server).await;
        }
        Mock::given(path("/broken.json")).respond_with(ResponseTemplate::new(503)).mount(&server).await;
        let tmp = tempfile::tempdir().unwrap();
        let roots = [tap, "independent"].map(String::from);
        let error = crate::preparation::prepare_using(&catalog, &roots, &BTreeMap::new(),
            &BTreeMap::new(), &tmp.path().join("out"), &mut Default::default()).await.unwrap_err();
        assert_eq!(error.to_string().lines().next().unwrap(), format!("Affected packages: {tap}"));
        assert!(error.to_string().contains("compiler: broken"));
    }

    #[cfg(feature = "integrated")]
    #[tokio::test]
    async fn migration_reports_each_affected_selection_and_keeps_transport_errors_separate() {
        let server = MockServer::start().await;
        for (name, deps) in [("a", vec!["shared"]), ("b", vec!["a"]), ("ok", vec![]), ("shared", vec![])] {
            let mut data = formula(name, &deps);
            if name == "shared" { data["disabled"] = json!(true); }
            Mock::given(path(format!("/{name}.json")))
                .respond_with(ResponseTemplate::new(200).set_body_json(data))
                .expect(1)
                .mount(&server).await;
        }
        let catalog = local(&server);
        let report = catalog.migration_failures(&["a".into(), "b".into(), "ok".into(), "missing".into()]).await.unwrap();
        assert_eq!(report.len(), 3);
        assert!(report["a"].contains("shared: formula is disabled"));
        assert_eq!(report["a"], report["b"]);
        assert_eq!(report["missing"], "formula unavailable");

        Mock::given(path("/offline.json")).respond_with(ResponseTemplate::new(503)).mount(&server).await;
        assert!(catalog.migration_failures(&["offline".into()]).await.unwrap_err().contains("503"));
    }

    #[tokio::test]
    async fn resolves_shared_dependencies_once_in_stable_order() {
        let server = MockServer::start().await;
        for (name, deps, delay) in [
            ("a", vec!["shared"], 50),
            ("b", vec!["shared"], 0),
            ("shared", vec![], 0),
        ] {
            Mock::given(path(format!("/{name}.json")))
                .respond_with(
                    ResponseTemplate::new(200)
                        .set_body_json(formula(name, &deps))
                        .set_delay(Duration::from_millis(delay)),
                )
                .expect(1)
                .mount(&server)
                .await;
        }
        let packages = local(&server)
            .resolve(&["a".into(), "b".into(), "a".into()])
            .await
            .unwrap();
        assert_eq!(
            packages
                .iter()
                .map(|p| p.formula.name.as_str())
                .collect::<Vec<_>>(),
            ["shared", "a", "b"]
        );
    }

    #[tokio::test]
    async fn preparation_counts_dependencies_separately_from_requested_packages() {
        let server = MockServer::start().await;
        let roots: Vec<_> = (0..28).map(|n| format!("app{n}")).collect();
        Mock::given(wiremock::matchers::method("GET"))
            .respond_with(|request: &wiremock::Request| {
                let name = request.url.path().trim_start_matches('/').trim_end_matches(".json");
                let dependencies: Vec<_> = (0..9).filter(|_| name.starts_with("app"))
                    .map(|n| format!("lib-{name}-{n}")).collect();
                let deps: Vec<_> = dependencies.iter().map(String::as_str).collect();
                ResponseTemplate::new(200).set_body_json(formula(name, &deps))
            })
            .mount(&server).await;
        let packages = local(&server).resolve(&roots).await.unwrap();
        assert_eq!(packages.len(), 280);
    }

    #[tokio::test]
    async fn starts_eight_requests_without_waiting_for_responses() {
        use std::sync::{
            Arc,
            atomic::{AtomicUsize, Ordering},
        };
        let server = MockServer::start().await;
        let started = Arc::new(AtomicUsize::new(0));
        let signal = Arc::new(tokio::sync::Notify::new());
        let count = started.clone();
        let notify = signal.clone();
        Mock::given(wiremock::matchers::method("GET"))
            .respond_with(move |_: &wiremock::Request| {
                count.fetch_add(1, Ordering::SeqCst);
                notify.notify_one();
                ResponseTemplate::new(200)
                    .set_body_json(formula("x", &[]))
                    .set_delay(Duration::from_secs(10))
            })
            .mount(&server)
            .await;
        let catalog = local(&server);
        let names = (0..24).map(|n| format!("p{n}")).collect::<Vec<_>>();
        let task = tokio::spawn(async move { catalog.fetch_all(&names).await });
        tokio::time::timeout(Duration::from_secs(2), async {
            while started.load(Ordering::SeqCst) < CONCURRENCY {
                signal.notified().await;
            }
        })
        .await
        .expect("requests must start concurrently, before any response");
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert_eq!(started.load(Ordering::SeqCst), CONCURRENCY);
        task.abort();
        let _ = task.await;
    }

    #[tokio::test]
    async fn bounds_chunked_bodies_without_content_length() {
        use std::io::{Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            stream
                .set_write_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            let mut request = [0; 4096];
            let mut used = 0;
            while !request[..used].ends_with(b"\r\n\r\n") {
                let read = stream.read(&mut request[used..]).unwrap();
                assert!(read > 0, "incomplete HTTP request");
                used += read;
            }
            stream
                .write_all(
                    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n",
                )
                .unwrap();
            let chunk = vec![b' '; 65536];
            for _ in 0..=MAX_METADATA_BYTES / chunk.len() {
                if stream
                    .write_all(b"10000\r\n")
                    .and_then(|_| stream.write_all(&chunk))
                    .and_then(|_| stream.write_all(b"\r\n"))
                    .is_err()
                {
                    break;
                }
            }
            let _ = stream.write_all(b"0\r\n\r\n");
        });
        let catalog = Catalog {
            pins: core_pins::Pins::fixture(),
            dynamic: BTreeMap::new(),
            client: reqwest::Client::builder().no_proxy().build().unwrap(),
            freshness_base_url: format!("http://{address}/brew"),
            base_url: format!("http://{address}"),
        };
        let error = catalog.fetch("large").await.unwrap_err();
        assert!(error.contains("exceeds 2 MiB"), "{error}");
        server.join().unwrap();
    }

    #[tokio::test]
    async fn rejects_http_errors_redirects_oversized_and_untrusted_metadata() {
        let server = MockServer::start().await;
        let mut untrusted = formula("untrusted", &[]);
        untrusted["tap"] = "third/party".into();
        for (name, response, message) in [
            ("missing", ResponseTemplate::new(404), "No such formula."),
            (
                "redirect",
                ResponseTemplate::new(302)
                    .insert_header("Location", format!("{}/target.json", server.uri())),
                "HTTP 302",
            ),
            (
                "large",
                ResponseTemplate::new(200).set_body_bytes(vec![b' '; MAX_METADATA_BYTES + 1]),
                "exceeds 2 MiB",
            ),
            (
                "untrusted",
                ResponseTemplate::new(200).set_body_json(untrusted),
                "not from homebrew/core",
            ),
        ] {
            Mock::given(path(format!("/{name}.json")))
                .respond_with(response)
                .expect(1)
                .mount(&server)
                .await;
            let error = local(&server).fetch(name).await.unwrap_err();
            assert!(error.contains(message), "{error}");
            if name != "missing" {
                assert!(error.contains(name), "{error}");
            }
        }
        assert!(local(&server).fetch("../escape").await.is_err());
        assert_eq!(server.received_requests().await.unwrap().len(), 5);
        let mut production = Catalog::new().unwrap();
        production.pins = core_pins::Pins::fixture();
        production.base_url = server.uri();
        assert!(production.fetch("plaintext").await.is_err());
        assert_eq!(server.received_requests().await.unwrap().len(), 5);
    }
}

#[cfg(all(test, feature = "integrated"))]
mod isotope_tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};

    #[tokio::test]
    async fn gh_never_fetches_a_bottle_even_as_a_dependency() {
        let server = MockServer::start().await;
        let sha = "a".repeat(64);
        Mock::given(path("/parent.json")).respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "name":"parent", "tap":"homebrew/core", "versions":{"stable":"1"}, "dependencies":["gh"],
            "bottle":{"stable":{"files":{"all":{"cellar":":any_skip_relocation", "sha256":sha,
                "url":format!("https://ghcr.io/v2/homebrew/core/parent/blobs/sha256:{sha}")}}}}
        }))).expect(1).mount(&server).await;
        Mock::given(path("/gh.json"))
            .respond_with(ResponseTemplate::new(500))
            .expect(0)
            .mount(&server)
            .await;
        let catalog = Catalog {
            pins: core_pins::Pins::fixture(),
            dynamic: BTreeMap::new(),
            client: reqwest::Client::new(),
            freshness_base_url: format!("{}/brew", server.uri()),
            base_url: server.uri(),
        };
        let packages = catalog.resolve(&["parent".into()]).await.unwrap();
        assert_eq!(packages[0].formula.name, "gh");
        assert_eq!(packages[0].source, PackageSource::Isotope);
        assert!(packages[0].formula.bottle.stable.files.is_empty());
        assert_eq!(packages[1].source, PackageSource::Homebrew);
    }

    #[test]
    fn upstream_metadata_cannot_claim_isotope_authority() {
        let package = parse(br#"{"name":"ordinary","tap":"homebrew/core","irnbru_source":"isotope","versions":{"stable":"1"},"dependencies":[],"bottle":{"stable":{"files":{}}}}"#).unwrap();
        assert_eq!(package.source, PackageSource::Homebrew);
    }
}

#[cfg(all(test, feature = "integrated"))]
mod isotope_alias_tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};
    #[tokio::test]
    async fn canonical_gh_alias_cannot_reintroduce_the_bottle() {
        let server = MockServer::start().await;
        Mock::given(path("/alias.json"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "name":"gh", "tap":"homebrew/core", "versions":{"stable":"999"}, "dependencies":[],
                "bottle":{"stable":{"files":{}}}
            })))
            .mount(&server)
            .await;
        let catalog = Catalog {
            pins: core_pins::Pins::fixture(),
            dynamic: BTreeMap::new(),
            client: reqwest::Client::new(),
            freshness_base_url: format!("{}/brew", server.uri()),
            base_url: server.uri(),
        };
        let packages = catalog.resolve(&["alias".into()]).await.unwrap();
        assert_eq!(packages.len(), 1);
        assert_eq!(packages[0].source, PackageSource::Isotope);
        assert_eq!(packages[0].formula.versions.stable, "managed");
    }
}

#[cfg(test)]
mod executable_tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::path};
    #[test]
    fn matches_executables_exactly_and_validates_formula_names() {
        assert_eq!(
            executable_providers(
                "zopflipng",
                "zopfli(1.0):zopfli zopflipng\nzopfli:zopflipng\nother:zopflipng-extra\n../bad:zopflipng\n"
            ),
            vec!["zopfli"]
        );
        assert!(executable_providers("absent", "zopfli:zopflipng").is_empty());
    }
    #[tokio::test]
    async fn missing_formula_suggests_provider_without_installing_it() {
        let server = MockServer::start().await;
        Mock::given(path("/zopflipng.json"))
            .respond_with(ResponseTemplate::new(404))
            .mount(&server)
            .await;
        Mock::given(path("/internal/executables.txt"))
            .respond_with(ResponseTemplate::new(200).set_body_string("zopfli:zopfli zopflipng\n"))
            .mount(&server)
            .await;
        let catalog = Catalog::for_update_test(server.uri());
        assert_eq!(
            catalog.fetch("zopflipng").await.unwrap_err(),
            "No such formula. Did you mean: zopfli"
        );
        assert_eq!(
            catalog.fetch("unknown").await.unwrap_err(),
            "No such formula."
        );
    }
}

#[cfg(all(test, feature = "integrated"))]
mod core_audit;
