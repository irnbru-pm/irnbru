use std::path::Path;

use zb_core::{Formula, SelectedBottle, select_bottle};

use crate::PREFIX;

/// Accept bare core names only, before they reach URL or filesystem code.
pub fn core_name(name: &str) -> Result<(), String> {
    if name.is_empty()
        || !name.as_bytes()[0].is_ascii_lowercase() && !name.as_bytes()[0].is_ascii_digit()
        || !name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"+-.@_".contains(&b))
        || name.contains("..")
    {
        return Err(format!(
            "{name:?}: expected a bare Homebrew core formula name"
        ));
    }
    Ok(())
}

/// No source fallback: a rejected bottle remains a rejected installation.
pub fn core_bottle(formula: &Formula) -> Result<SelectedBottle, String> {
    core_name(&formula.name)?;
    let bottle = select_bottle(formula).map_err(|e| e.to_string())?;
    if !bottle.is_pourable_into(Path::new(PREFIX)) {
        return Err(format!(
            "{}: bottle cannot relocate to {PREFIX}",
            formula.name
        ));
    }
    validate_bottle_location(&bottle.url, &bottle.sha256)?;
    Ok(bottle)
}

fn validate_bottle_location(url: &str, sha: &str) -> Result<(), String> {
    let Some(path) = url.strip_prefix("https://ghcr.io/v2/homebrew/core/") else {
        return Err("only official Homebrew core bottle URLs are supported".into());
    };
    let suffix = format!("/blobs/sha256:{sha}");
    let Some(repository) = path.strip_suffix(&suffix) else {
        return Err("bottle URL must identify its declared SHA-256 digest".into());
    };
    if sha.len() != 64
        || !sha.bytes().all(|b| b.is_ascii_hexdigit())
        || repository.is_empty()
        || repository.split('/').any(|part| core_name(part).is_err())
    {
        return Err("invalid core bottle repository or SHA-256 digest".into());
    }
    Ok(())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Operation {
    Read,
    DownloadCleanup,
    Install,
    Upgrade,
    Uninstall,
    ServiceStart,
    ServiceStop,
    ServiceRestart,
}

impl Operation {
    pub fn needs_approval(self) -> bool {
        !matches!(self, Self::Read | Self::DownloadCleanup)
    }
}

/// Absence of a working approval transport must never become permission.
pub fn authorize(
    operation: Operation,
    real_uid: u32,
    administrator: bool,
    vault_enabled: bool,
    approved: bool,
) -> Result<(), &'static str> {
    if real_uid == 0 {
        return Err("bru refuses to run as root");
    }
    if operation != Operation::Read && !administrator {
        return Err("modifications require a macOS administrator");
    }
    if operation.needs_approval() && vault_enabled && !approved {
        return Err("Automic Vault approval is required; refusing the operation");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_taps_casks_urls_and_path_injection() {
        for name in [
            "",
            "../x",
            "a/../../x",
            "homebrew/core/jq",
            "cask:firefox",
            "https://x",
            "-x",
            "x\n",
        ] {
            assert!(core_name(name).is_err(), "{name:?}");
        }
        for name in ["jq", "openssl@3", "gtk+3", "7zip", "pkg-config"] {
            assert!(core_name(name).is_ok(), "{name}");
        }
    }

    #[test]
    fn checks_registry_and_digest_together() {
        let sha = "a".repeat(64);
        assert!(
            validate_bottle_location(
                &format!("https://ghcr.io/v2/homebrew/core/jq/blobs/sha256:{sha}"),
                &sha
            )
            .is_ok()
        );
        for url in [
            format!("https://ghcr.io.evil/v2/homebrew/core/jq/blobs/sha256:{sha}"),
            format!("https://ghcr.io/v2/other/core/jq/blobs/sha256:{sha}"),
            format!("https://ghcr.io/v2/homebrew/core/../jq/blobs/sha256:{sha}"),
            format!("https://ghcr.io/v2/homebrew/core/jq/blobs/sha256:{sha}?x"),
        ] {
            assert!(validate_bottle_location(&url, &sha).is_err());
        }
    }

    #[test]
    fn vault_failure_never_grants_permission() {
        for operation in [
            Operation::Install,
            Operation::Upgrade,
            Operation::Uninstall,
            Operation::ServiceStart,
            Operation::ServiceStop,
            Operation::ServiceRestart,
        ] {
            assert!(authorize(operation, 501, true, true, false).is_err());
            assert!(authorize(operation, 501, true, true, true).is_ok());
            assert!(authorize(operation, 501, true, false, false).is_ok());
            assert!(authorize(operation, 501, false, false, false).is_err());
        }
        assert!(authorize(Operation::Read, 501, false, true, false).is_ok());
        assert!(authorize(Operation::DownloadCleanup, 501, true, true, false).is_ok());
        assert!(authorize(Operation::Read, 0, true, false, false).is_err());
    }
}
