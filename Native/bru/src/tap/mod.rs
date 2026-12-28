pub(crate) mod review;
pub mod redirect;
mod archive;
pub(crate) mod git;
pub mod npm;
pub mod python;
pub mod build;
mod gomod;
pub(crate) mod build_dependencies;
use crate::Result;

mod completion;
pub mod homebrew;
pub mod invocation;
mod runtime;

fn stop_child(child: &mut std::process::Child) {
    drop(child.stdin.take());
    // An interpreter may be waiting for a build reply that will never arrive.
    // If termination is denied, only reap an already exited child.
    if child.kill().is_ok() {
        let _ = child.wait();
    } else {
        let _ = child.try_wait();
    }
}

pub fn canonical_qualified(name: &str) -> &str {
    match name {
        "steipete/tap/gogcli" => "openclaw/tap/gogcli",
        "steipete/tap/wacli" => "openclaw/tap/wacli",
        "steipete/tap/goplaces" => "openclaw/tap/goplaces",
        "yakitrak/yakitrak/obsidian-cli" => "yakitrak/yakitrak/notesmd-cli",
        _ => name,
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
