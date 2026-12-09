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
