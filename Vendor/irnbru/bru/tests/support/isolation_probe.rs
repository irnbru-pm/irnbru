// Developer-only executable, never embedded in IrnBru.
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().collect();
    let job = std::path::Path::new(&args[1]);
    let sentinel = std::path::Path::new(&args[2]);
    // Prove ordinary filesystem permissions permit these before confinement.
    assert_eq!(std::fs::read(sentinel)?, b"isolation sentinel");
    bru::preparation_sandbox::enter(job)?;
    std::fs::write(job.join("allowed"), b"job write")?;
    assert!(std::fs::read(sentinel).is_err(), "sandbox allowed an unrelated read");
    assert!(std::fs::OpenOptions::new().write(true).open(sentinel).is_err(), "sandbox allowed an unrelated write");
    assert!(std::process::Command::new("/usr/bin/true").status().is_err(), "sandbox allowed arbitrary execution");
    println!("PASS: job writes allowed; unrelated reads/writes and arbitrary execution denied.");
    Ok(())
}
