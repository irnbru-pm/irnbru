// Developer-only executable, never embedded in IrnBru.
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().collect();
    let job = std::path::Path::new(&args[1]);
    let sentinel = std::path::Path::new(&args[2]);
    // Prove ordinary filesystem permissions permit these before confinement.
    assert_eq!(std::fs::read(sentinel)?, b"isolation sentinel");
    bru::preparation_sandbox::enter(job)?;
    std::fs::write(job.join("allowed"), b"job write")?;
    assert!(
        std::fs::read(sentinel).is_err(),
        "sandbox allowed an unrelated read"
    );
    assert!(
        std::fs::OpenOptions::new()
            .write(true)
            .open(sentinel)
            .is_err(),
        "sandbox allowed an unrelated write"
    );
    assert!(
        std::process::Command::new("/usr/bin/true")
            .status()
            .is_err(),
        "sandbox allowed arbitrary execution"
    );
    println!("PASS: job writes allowed; unrelated reads/writes and arbitrary execution denied.");
    if args.get(3).is_some_and(|value| value == "--ca") {
        let context = zb_io::installer::post_install::PostInstallContext {
            prefix: job.into(),
            cellar: job.into(),
            name: "ca-certificates".into(),
            version: String::new(),
            keg: job.join("ca"),
            temp: job.into(),
            cache: job.into(),
        };
        let bytes = zb_io::installer::post_install::build_reviewed_ca_bundle(&context)
            .map_err(|error| error.to_string())?;
        assert_eq!(
            bytes,
            std::fs::read(job.join("ca/runtime/cert.pem"))?,
            "isolated account produced a different trust snapshot"
        );
        println!("PASS: isolated system trust snapshot matches the unprivileged preparation.");
    }
    Ok(())
}
