use super::{Result, fs, hash};
use serde_json::{Value, json};
use std::{io::Write, os::unix::fs::symlink, path::Path};

fn recipe(name: &str) -> Option<(Value, &'static str)> {
    Some(match name {
        "boring" => (json!([{"type": "terminate_process", "name": "boring"}]), concat!(
            "# After upgrading, stop any running tunnels from your existing Boring process.\n",
            "# Restart them using the upgraded Boring."
        )),
        "opensearch" => (json!([{
            "type": "run", "command": {"base": "bin", "path": "opensearch-keystore"}, "args": ["create"],
            "guards": [{"path": "{{etc}}/opensearch/opensearch.keystore", "condition": "unless_exists", "id": "1"}]
        }]), concat!(
            "# As the service account, make a writable copy of the config if you need one.\n",
            "$ mkdir -p \"$HOME/.config/opensearch\"\n",
            "$ cp -Rn /opt/bru/etc/opensearch/. \"$HOME/.config/opensearch\"\n",
            "$ export OPENSEARCH_PATH_CONF=\"$HOME/.config/opensearch\"\n",
            "$ test -e \"$OPENSEARCH_PATH_CONF/opensearch.keystore\" || /opt/bru/opt/opensearch/bin/opensearch-keystore create\n",
            "# Before starting, configure credentials and give the service account write access to\n",
            "# /var/lib/opensearch, /var/log/opensearch, /var/opensearch/plugins and /var/opensearch/extensions."
        )),
        "openssh" => (serde_json::from_str(include_str!("../../preparation/openssh.json")).expect("reviewed OpenSSH recipe"), concat!(
            "$ sudo /opt/bru/opt/openssh/bin/ssh-keygen -A  # generate missing host keys\n",
            "$ sudo /opt/bru/opt/openssh/sbin/sshd -t  # check the configuration before starting or restarting sshd"
        )),
        "orientdb" => (json!([
            {"type": "touch", "path": {"path": "{{var}}/log/orientdb/orientdb.err"}},
            {"type": "touch", "path": {"path": "{{var}}/log/orientdb/orientdb.log"}},
            {"type": "run", "command": {"base": "libexec", "path": "post-install"}}
        ]), concat!(
            "# Give the service account write access to /var/db/orientdb, /var/log/orientdb and /var/run/orientdb.\n",
            "$ cp -n /opt/bru/opt/orientdb/libexec/config/orientdb-server-config.xml \"$HOME/orientdb-server-config.xml\"\n",
            "$ export CONFIG_FILE=\"$HOME/orientdb-server-config.xml\"\n",
            "# Set ORIENTDB_ROOT_PASSWORD in the service environment for first startup.\n",
            "$ /opt/bru/opt/orientdb/bin/orientdb start  # run as the service account"
        )),
        "planetiler" => (json!([{
            "type": "run", "command": {"base": "bin", "path": "planetiler"}, "args": ["setup"]
        }]), "$ planetiler setup  # optional, warm your cache for later launches"),
        _ => return None,
    })
}

pub(super) fn notice(name: &str, metadata: &Value) -> Result<Option<&'static str>> {
    let Some((expected, message)) = recipe(name) else { return Ok(None); };
    if metadata["post_install_steps"] != expected {
        return Err("unreviewed post-install recipe".into());
    }
    Ok(Some(message))
}

pub(super) fn prepare(name: &str, metadata: &Value, root: &Path) -> Result<()> {
    if notice(name, metadata)?.is_none() { return Ok(()); }
    match name {
        "orientdb" => {
            let script = root.join("libexec/post-install");
            if script.canonicalize()? != script || !fs::symlink_metadata(&script)?.is_file()
                || hash(&fs::read(&script)?) != "452bc228e76d23de38587ed92d21ba0f1b5637974271232afac1a22d65ab94b6" {
                return Err("OrientDB post-install script changed; review required".into());
            }
            // This private hook sets a published default password and starts the server.
            fs::remove_file(script)?;
        }
        "opensearch" => {
            for name in ["plugins", "extensions"] {
                let parent = root.join("libexec");
                let link = parent.join(name);
                if parent.canonicalize()? != parent
                    || fs::read_link(&link)? != Path::new(&format!("../../../../var/opensearch/{name}")) {
                    return Err("unreviewed OpenSearch runtime path".into());
                }
                fs::remove_file(&link)?;
                symlink(format!("/var/opensearch/{name}"), &link)?;
            }
        }
        "planetiler" => {
            // The upstream launcher already defaults to the current user's cache.
            // Its Brew wrapper hard-codes the shared var directory and masks that default.
            let launcher = root.join("bin/planetiler");
            let fixed = r#" PLANETILER_CACHE_DIR="@@HOMEBREW_PREFIX@@/var/planetiler""#;
            if launcher.canonicalize()? != launcher || !fs::symlink_metadata(&launcher)?.is_file() {
                return Err("unexpected Planetiler wrapper".into());
            }
            let script = fs::read_to_string(&launcher)?;
            if script.matches(fixed).count() != 1 { return Err("Planetiler cache path changed; review required".into()); }
            let mut updated = tempfile::NamedTempFile::new_in(root.join("bin"))?;
            updated.write_all(script.replacen(fixed, "", 1).as_bytes())?;
            updated.as_file().set_permissions(fs::symlink_metadata(&launcher)?.permissions())?;
            updated.persist(launcher)?;
        }
        _ => {}
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn manual_recipes_require_exact_order_and_arguments() {
        for name in ["boring", "opensearch", "openssh", "orientdb", "planetiler"] {
            let (steps, expected) = recipe(name).unwrap();
            let mut metadata = json!({"post_install_steps": steps});
            assert_eq!(notice(name, &metadata).unwrap(), Some(expected));
            metadata["post_install_steps"][0]["surprise"] = true.into();
            assert!(notice(name, &metadata).is_err());
        }
    }
}
