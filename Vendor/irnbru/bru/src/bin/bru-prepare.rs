fn main() -> bru::manager::Result<()> {
    let mut args = std::env::args().skip(1);
    let output = args
        .next()
        .ok_or("usage: bru-prepare NEW-DIRECTORY FORMULA...")?;
    let names = args.collect::<Vec<_>>();
    if names.is_empty() {
        return Err("at least one formula is required".into());
    }
    bru::cancel::install()?;
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?
        .block_on(bru::preparation::prepare(
            &names,
            std::path::Path::new(&output),
        ))
}
