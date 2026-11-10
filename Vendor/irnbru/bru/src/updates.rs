use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};
pub fn check(prefix: &Path) {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let stamp = prefix.join(".state/version-check");
    if std::fs::read_to_string(&stamp)
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
        .is_some_and(|last| now.saturating_sub(last) < 86400)
    {
        return;
    }
    if std::fs::write(&stamp, now.to_string()).is_err() {
        return;
    }
    let Ok(output) = crate::identity::clean_command("/usr/bin/curl")
        .args([
            "--disable",
            "-fsS",
            "--proto",
            "=https",
            "--max-time",
            "2",
            "--max-filesize",
            "128",
            "https://mxcl.dev/irnbru/VERSION",
        ])
        .output()
    else {
        return;
    };
    if !output.status.success() {
        return;
    }
    let text = String::from_utf8_lossy(&output.stdout);
    let latest = text.trim();
    fn version(s: &str) -> Option<Vec<u64>> {
        s.strip_prefix('v')
            .unwrap_or(s)
            .split('.')
            .map(|s| s.parse().ok())
            .collect()
    }
    if let (Some(latest_number), Some(current)) =
        (version(latest), version(env!("CARGO_PKG_VERSION")))
        && latest_number > current
    {
        crate::progress::suspend(|| {
            eprintln!(
                "bru {latest} is available. Update this local installation by rerunning ./scripts/install.sh from the checkout."
            )
        });
    }
}
