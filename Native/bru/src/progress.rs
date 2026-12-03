//! Adapted from pkgx's crates/cli/src/spinner.rs (Apache-2.0).
//! Copyright 2022–23 pkgx inc. See the root LICENSE and Docs/provenance.md.
//! Changes: honest totals, retry resets, non-TTY output, and automatic cleanup.
use indicatif::{MultiProgress, ProgressBar, ProgressDrawTarget, ProgressState, ProgressStyle};
use std::{
    collections::BTreeMap,
    fmt::Write,
    io::IsTerminal,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use zb_io::progress::InstallProgress;

// Remember presentation capability before privileged environment sanitization.
// No caller-controlled terminal settings are restored to subprocess environments.
static DISPLAY: OnceLock<MultiProgress> = OnceLock::new();
pub fn configure() {
    DISPLAY.get_or_init(|| {
        // Cache color policy, including NO_COLOR, before the environment is cleared.
        let _ = console::colors_enabled_stderr();
        console::set_colors_enabled(
            std::io::stdout().is_terminal()
                && !console::is_dumb()
                && std::env::var_os("NO_COLOR").is_none()
                && console::colors_enabled(),
        );
        let target = if std::io::stderr().is_terminal() && !console::is_dumb() {
            ProgressDrawTarget::stderr()
        } else {
            ProgressDrawTarget::hidden()
        };
        MultiProgress::with_draw_target(target)
    });
}

/// Print output without colliding with a live terminal frame.
pub fn suspend<T>(f: impl FnOnce() -> T) -> T {
    match DISPLAY.get() {
        Some(display) => display.suspend(f),
        None => f(),
    }
}

#[derive(Default)]
struct Transfer {
    bytes: u64,
    total: Option<u64>,
    complete: bool,
}
struct Inner {
    bar: ProgressBar,
    known: AtomicBool,
    transfers: Mutex<BTreeMap<String, Transfer>>,
}
impl Drop for Inner {
    fn drop(&mut self) {
        self.bar.finish_and_clear();
        if let Some(display) = DISPLAY.get() {
            display.remove(&self.bar);
        }
    }
}
#[derive(Clone)]
pub struct Progress(Arc<Inner>);
impl Progress {
    pub fn start(message: &str) -> Self {
        configure();
        let bar = DISPLAY.get().unwrap().add(ProgressBar::new_spinner());
        bar.set_style(spinner_style());
        bar.enable_steady_tick(Duration::from_millis(100));
        let progress = Self(Arc::new(Inner {
            bar,
            known: AtomicBool::new(false),
            transfers: Mutex::new(BTreeMap::new()),
        }));
        progress.phase(message.to_owned());
        progress
    }
    pub fn downloads(&self, names: impl IntoIterator<Item = String>) {
        self.download_sizes(names.into_iter().map(|name| (name, None)));
    }
    pub fn download_sizes(&self, sizes: impl IntoIterator<Item = (String, Option<u64>)>) {
        *self.0.transfers.lock().unwrap() = sizes
            .into_iter()
            .map(|(name, total)| {
                (
                    name,
                    Transfer {
                        total,
                        ..Transfer::default()
                    },
                )
            })
            .collect();
        self.0.bar.reset_elapsed();
        self.0.bar.reset_eta();
        self.0.bar.set_position(0);
        self.phase("downloading packages…".into());
        let (_, total) = totals(&self.0.transfers.lock().unwrap());
        if let Some(total) = total.filter(|n| *n > 0) {
            self.0.bar.set_length(total);
            self.0.known.store(true, Ordering::Relaxed);
            self.0.bar.set_style(bar_style());
        } else {
            self.0.bar.set_style(download_spinner_style());
        }
    }
    pub fn finish(&self) {
        self.0.bar.finish_and_clear();
    }
    pub fn installed(&self, prefix: &std::path::Path) {
        self.message(prefix.display().to_string());
    }
    pub fn event(&self, event: InstallProgress) {
        let mut transfers = self.0.transfers.lock().unwrap();
        match event {
            InstallProgress::DownloadStarted { name, total_bytes } => {
                let total = total_bytes.or_else(|| transfers.get(&name).and_then(|t| t.total));
                transfers.insert(
                    name,
                    Transfer {
                        bytes: 0,
                        total,
                        complete: false,
                    },
                );
            }
            InstallProgress::DownloadProgress {
                name,
                downloaded,
                total_bytes,
            } => {
                let total = total_bytes.or_else(|| transfers.get(&name).and_then(|t| t.total));
                transfers.insert(
                    name,
                    Transfer {
                        bytes: downloaded,
                        total,
                        complete: false,
                    },
                );
            }
            InstallProgress::DownloadCompleted { name, total_bytes } => {
                transfers.insert(
                    name,
                    Transfer {
                        bytes: total_bytes,
                        total: Some(total_bytes),
                        complete: true,
                    },
                );
            }
            _ => return,
        }
        self.render_transfers(&transfers);
    }
    pub fn download_size(&self, name: &str, size: u64) {
        let mut transfers = self.0.transfers.lock().unwrap();
        if let Some(transfer) = transfers.get_mut(name) {
            // GET headers and completed transfers take precedence over late HEAD responses.
            transfer.total.get_or_insert(size);
        }
        self.render_transfers(&transfers);
    }
    fn render_transfers(&self, transfers: &BTreeMap<String, Transfer>) {
        if !transfers.is_empty() && transfers.values().all(|t| t.complete) {
            self.phase("unpacking and relocating…".into());
            return;
        }
        let (bytes, total) = totals(transfers);
        let total = total.filter(|total| *total > 0);
        let was_known = self.0.known.swap(total.is_some(), Ordering::Relaxed);
        if let Some(total) = total {
            if !was_known {
                self.0.bar.set_style(bar_style());
                self.0.bar.enable_steady_tick(Duration::from_millis(50));
            }
            self.0.bar.set_length(total);
            self.0.bar.set_position(bytes);
        } else {
            if was_known {
                self.0.bar.set_style(download_spinner_style());
            }
            self.0.bar.set_position(bytes);
        }
    }
    pub fn phase(&self, message: String) {
        self.0.known.store(false, Ordering::Relaxed);
        self.0.bar.set_style(spinner_style());
        self.0.bar.enable_steady_tick(Duration::from_millis(100));
        if self.0.bar.is_hidden() {
            eprintln!("{message}");
        }
        self.0.bar.set_message(message);
        self.0.bar.tick();
    }
    pub fn activating(&self, name: &str) {
        self.phase(format!("installing {name}…"));
    }
    pub fn message(&self, message: String) {
        if self.0.bar.is_hidden() {
            eprintln!("{message}");
        } else {
            self.0.bar.println(message);
        }
    }
}
fn totals(transfers: &BTreeMap<String, Transfer>) -> (u64, Option<u64>) {
    let bytes = transfers.values().map(|v| v.bytes).sum();
    let total = transfers.values().map(|v| v.total).sum();
    (bytes, total)
}
fn spinner_style() -> ProgressStyle {
    ProgressStyle::default_spinner()
}
fn download_spinner_style() -> ProgressStyle {
    ProgressStyle::with_template("{spinner} {bytes} downloaded {bytes_per_sec:.dim}").unwrap()
}
fn bar_style() -> ProgressStyle {
    ProgressStyle::with_template(
        "{elapsed:.dim} [{wide_bar:.red}] {percent}% {bytes_per_sec:.dim} {transfer:.dim}",
    )
    .unwrap()
    .with_key("elapsed", |state: &ProgressState, w: &mut dyn Write| {
        let seconds = state.elapsed().as_secs_f64();
        let _ = write!(
            w,
            "{:.precision$}s",
            seconds,
            precision = precision(seconds)
        );
    })
    .with_key("transfer", |state: &ProgressState, w: &mut dyn Write| {
        let (right, divisor) = pretty_size(state.len().unwrap_or(0));
        let left = state.pos() as f64 / divisor as f64;
        let _ = write!(
            w,
            "{:.precision$}/{right}",
            left,
            precision = precision(left)
        );
    })
    // Repeated Unicode symbols can occupy different cell widths across terminals.
    .progress_chars("o ")
}
fn pretty_size(n: u64) -> (String, u64) {
    let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"];
    let thousands = n.max(1).ilog(1024) as usize;
    let divisor = 1024u64.pow(thousands as u32);
    let size = n as f64 / divisor as f64;
    let precision = if thousands == 0 { 0 } else { precision(size) };
    (format!("{size:.precision$} {}", units[thousands]), divisor)
}
fn precision(n: f64) -> usize {
    2 - (n.log10().clamp(0.0, 2.0) as usize)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn queued_and_unknown_sizes_hide_total_and_retries_replace_bytes() {
        let p = Progress::start("resolving…");
        p.downloads(["a".into(), "b".into()]);
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded: 90,
            total_bytes: Some(100),
        });
        assert_eq!(totals(&p.0.transfers.lock().unwrap()), (90, None));
        p.event(InstallProgress::DownloadStarted {
            name: "a".into(),
            total_bytes: Some(100),
        });
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded: 10,
            total_bytes: Some(100),
        });
        p.event(InstallProgress::DownloadCompleted {
            name: "b".into(),
            total_bytes: 0,
        });
        assert_eq!(totals(&p.0.transfers.lock().unwrap()), (10, Some(100)));
        p.event(InstallProgress::DownloadStarted {
            name: "a".into(),
            total_bytes: None,
        });
        assert_eq!(totals(&p.0.transfers.lock().unwrap()), (0, Some(100)));
        assert!(p.0.known.load(Ordering::Relaxed));
        p.event(InstallProgress::DownloadCompleted {
            name: "a".into(),
            total_bytes: 120,
        });
        assert_eq!(totals(&p.0.transfers.lock().unwrap()), (120, Some(120)));
    }
    #[test]
    fn total_covers_the_whole_plan_before_percentage_is_shown() {
        let p = Progress::start("resolving…");
        p.downloads(["a".into(), "b".into()]);
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded: 90,
            total_bytes: Some(100),
        });
        assert!(!p.0.known.load(Ordering::Relaxed));
        p.event(InstallProgress::DownloadStarted {
            name: "b".into(),
            total_bytes: Some(200),
        });
        assert!(p.0.known.load(Ordering::Relaxed));
        assert_eq!(p.0.bar.length(), Some(300));
        assert_eq!(p.0.bar.position(), 90);
        p.event(InstallProgress::DownloadCompleted {
            name: "a".into(),
            total_bytes: 100,
        });
        p.event(InstallProgress::DownloadProgress {
            name: "b".into(),
            downloaded: 50,
            total_bytes: Some(200),
        });
        assert_eq!(p.0.bar.length(), Some(300));
        assert_eq!(p.0.bar.position(), 150);
    }

    #[test]
    fn late_sizes_preserve_download_progress_and_get_totals() {
        let p = Progress::start("connecting…");
        p.downloads(["a".into(), "b".into()]);
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded: 50,
            total_bytes: Some(100),
        });
        assert_eq!(p.0.bar.position(), 50);
        assert!(!p.0.known.load(Ordering::Relaxed));
        p.download_size("a", 999);
        p.download_size("b", 200);
        assert_eq!(p.0.bar.position(), 50);
        assert_eq!(p.0.bar.length(), Some(300));
        assert!(p.0.known.load(Ordering::Relaxed));
    }

    #[test]
    fn preflight_total_includes_queued_bottles_and_survives_missing_get_length() {
        let p = Progress::start("checking sizes…");
        p.download_sizes([("a".into(), Some(100)), ("queued".into(), Some(200))]);
        assert!(p.0.known.load(Ordering::Relaxed));
        assert_eq!(p.0.bar.length(), Some(300));
        assert_eq!(p.0.bar.position(), 0);
        p.event(InstallProgress::DownloadStarted {
            name: "a".into(),
            total_bytes: None,
        });
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded: 50,
            total_bytes: None,
        });
        assert_eq!(p.0.bar.length(), Some(300));
        assert_eq!(p.0.bar.position(), 50);
    }

    #[test]
    fn sizes_include_zero_and_maximum() {
        assert_eq!(pretty_size(0), ("0 B".into(), 1));
        assert_eq!(pretty_size(1024), ("1.00 KiB".into(), 1024));
        assert!(pretty_size(u64::MAX).0.ends_with("EiB"));
    }
}
