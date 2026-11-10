use bru::{catalog::Catalog, policy};
use std::{path::PathBuf, sync::Arc};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let _caller = bru::identity::Caller::capture()?; // Refuse root before any preparation writes.
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.len() != 1 {
        return Err("usage: prepare-jq NEW-DIRECTORY".into());
    }
    let output = PathBuf::from(&args[0]);
    std::fs::create_dir(&output)?; // Never overwrite an existing staging directory.
    let output = output.canonicalize()?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    runtime.block_on(async {
        let packages = Catalog::new()?.resolve(&["jq".into()]).await?;
        let plan = irnbru_plan::plan(packages.clone())?;
        let reviewed: serde_json::Value = serde_json::from_str(include_str!("../../jq-plan.json"))?;
        if serde_json::to_value(&plan)? != reviewed {
            return Err("upstream jq plan changed; review the pinned plan before building".into());
        }
        for package in &packages {
            if !package.formula.post_install_steps.is_empty() {
                return Err("jq preparation does not permit installation hooks".into());
            }
        }
        std::fs::write(output.join("plan.json"), serde_json::to_vec_pretty(&plan)?)?;
        let downloader = zb_io::network::download::StreamingDownloader::default();
        for package in packages {
            let bottle = policy::core_bottle(&package.formula)?;
            let extracted = downloader
                .extract(
                    &bottle.url,
                    &bottle.sha256,
                    &package.formula.name,
                    Arc::new(|_| {}),
                    &output,
                )
                .await?;
            let source = extracted
                .path()
                .join(&package.formula.name)
                .join(package.formula.effective_version());
            if source.canonicalize()? != source || !source.is_dir() {
                return Err("unexpected bottle directory".into());
            }
            std::fs::rename(source, output.join(&package.formula.name))?;
        }
        Ok::<_, Box<dyn std::error::Error>>(())
    })
}
