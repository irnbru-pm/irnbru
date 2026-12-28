// Developer-only executable, never embedded in IrnBru.
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().collect();
    let job = std::path::Path::new(&args[1]);
    let sentinel = std::path::Path::new(&args[2]);
    // Prove ordinary filesystem permissions permit these before confinement.
    assert_eq!(std::fs::read(sentinel)?, b"isolation sentinel");
    // Formula interpreters start before the worker enters its own sandbox.
    // A failed build can leave Ruby waiting for a reply that will never arrive.
    let mut interpreter = std::process::Command::new("/bin/sleep").arg("10").spawn()?;
    bru::preparation_sandbox::enter(job)?;
    interpreter.kill().expect("worker cannot terminate its waiting child");
    interpreter.wait()?;
    // Signal zero checks permission without delivering a signal to the parent.
    assert_eq!(unsafe { libc::kill(libc::getppid(), 0) }, -1);
    println!("PASS: worker can terminate a prestarted child but cannot signal its parent.");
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
    let child = std::process::Command::new("/bin/bash")
        .args(["--noprofile", "--norc", "-c",
            "if printf bad > \"$1\"; then exit 1; fi; if /usr/bin/true; then exit 1; fi; printf child > \"$2\""])
        .arg("probe").arg(sentinel).arg(job.join("child-allowed"))
        .current_dir(job)
        .status()?;
    assert!(
        child.success(),
        "script child escaped or lost its job confinement"
    );
    println!("PASS: job writes allowed; unrelated reads/writes and arbitrary execution denied.");
    if args.get(3).is_some_and(|value| value == "--ca") {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(bru::preparation::prepare(
                &["ca-certificates".into()],
                &job.join("output"),
                &mut Default::default(),
            ))?;
        let manifests: Vec<_> = std::fs::read_dir(job.join("output/pkg/ca-certificates"))?
            .filter_map(Result::ok)
            .map(|e| e.path())
            .filter(|p| p.extension().is_some_and(|e| e == "json"))
            .collect();
        assert_eq!(manifests.len(), 1);
        let bundle = manifests[0]
            .with_extension("")
            .join("etc/ca-certificates/cert.pem");
        assert!(std::fs::read_to_string(bundle)?.contains("BEGIN CERTIFICATE"));
        println!("PASS: reviewed CA script ran under the job sandbox as the isolated account.");
    }
    Ok(())
}
