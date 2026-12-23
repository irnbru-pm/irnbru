use bru::catalog::Catalog;
use irnbru_plan::{plan, request};
fn run() -> Result<(), String> {
    request(&std::env::args().skip(1).collect::<Vec<_>>())?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| e.to_string())?;
    bru::catalog::use_checkout_catalog().map_err(|e| e.to_string())?;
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
