use super::{Result, fs, hash};
use std::path::Path;

pub(super) fn reviewed(name: &str, metadata: &serde_json::Value) -> Option<&'static str> {
    let digest = match name {
        "docbook" => "6bb6c5295f6867440bbcf57a0efc2a1dcd418bd8cc051d21bb16bc0647b6c755",
        "docbook-xsl" => "18530983a35dcae19dc18217d0aa47d893acffa2c0cb537f86925a4d896ef6e5",
        "texinfo" => "b8e80724e8397a134e0e6838420096c0697716f016381b8c52437d04c0a4aff8",
        _ => return None,
    };
    (metadata["post_install_steps"] == serde_json::json!([{
        "type": "run", "command": {"base": "libexec", "path": "post-install"}
    }])).then_some(digest)
}

pub(super) fn verify(name: &str, metadata: &serde_json::Value, root: &Path) -> Result<()> {
    let Some(digest) = reviewed(name, metadata) else { return Ok(()); };
    // The publisher reproduces only the catalog and index operations from these scripts.
    let script = root.join("libexec/post-install");
    if script.canonicalize()? != script || !fs::symlink_metadata(&script)?.is_file()
        || hash(&fs::read(script)?) != digest {
        return Err(format!("{name}: documentation post-install script changed; review required").into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn documentation_recipes_require_the_exact_invocation_and_script() {
        let mut metadata = serde_json::json!({"post_install_steps": [{
            "type": "run", "command": {"base": "libexec", "path": "post-install"}
        }]});
        assert!(reviewed("docbook", &metadata).is_some());
        assert!(reviewed("other", &metadata).is_none());
        let root = tempfile::tempdir().unwrap();
        let path = root.path().canonicalize().unwrap();
        fs::create_dir(path.join("libexec")).unwrap();
        fs::write(path.join("libexec/post-install"), "#!/bin/sh\nexit 0\n").unwrap();
        assert!(verify("docbook", &metadata, &path).is_err());
        metadata["post_install_steps"][0]["args"] = serde_json::json!(["--extra"]);
        assert!(reviewed("docbook", &metadata).is_none());
    }
}
