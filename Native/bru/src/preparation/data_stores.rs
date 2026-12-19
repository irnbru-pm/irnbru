//! Keep the bottle's packaged defaults and defer the reviewed runtime writes.
use super::{Result, fs, hash};
use serde_json::{Value, json};
use std::{
    os::unix::fs::{PermissionsExt, symlink},
    path::Path,
};
use zb_core::{PostInstallStep, StepAction};

const KAFKA_SCRIPT: &str = "4e2bfba87ee2a3fe15ad9437ded268d5f4b06b7623baa5c50b0b05a3cc904de6";
const MARIADB_CONFIG: &str = "9d591ee06541bf6241d129e7912d205296595b1a8ae6638cb0f9a39ab65a9e9c";
const MARIADB_LOCALHOST: &str = "08fd4be62454eb2cace261cbbbdce67bdec13995a8d138c03947293ba5afbbdb";
const MARIADB_DEDICATED_CONFIG: &str =
    "4bf8b13a98db6c8b145e734c2e41897633abe52f183b717f902d286234c9625e";

fn notice(message: impl Into<String>) -> PostInstallStep {
    PostInstallStep {
        guards: vec![],
        action: StepAction::Warn {
            message: message.into(),
        },
    }
}

fn mysql_initialize(using: &str) -> Value {
    json!({"type": "init_data_dir", "path": {"base": "var", "path": "mysql"}, "using": using})
}

fn mariadb_recipe(name: &str, metadata: &Value) -> bool {
    mysql_family(name) == Some("mariadb")
        && metadata["post_install_steps"] == json!([mysql_initialize("mariadb_install_db")])
}

fn mariadb_dedicated_recipe() -> Value {
    serde_json::from_str(include_str!("../../preparation/mariadb.json"))
        .expect("valid reviewed MariaDB recipe")
}

fn mysql_family(name: &str) -> Option<&str> {
    let Some((family, version)) = name.split_once('@') else {
        return Some(name);
    };
    let (major, minor) = version.split_once('.')?;
    [major, minor]
        .iter()
        .all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
        .then_some(family)
}

fn kafka_recipe() -> Value {
    json!([
        {"type": "mkdir_p", "path": {"base": "var", "path": "log/kafka"}},
        {"type": "run", "command": {"base": "libexec", "path": "post-install"},
         "guards": [{"base": "var", "path": "lib/kraft-combined-logs/meta.properties",
                     "condition": "unless_exists", "id": "1"}]}
    ])
}

pub(super) fn reviewed(name: &str, metadata: &Value) -> Option<Vec<PostInstallStep>> {
    let steps = &metadata["post_install_steps"];
    if name == "cayley" {
        let guard =
            json!({"base": "var", "path": "cayley", "condition": "unless_exists", "id": "1"});
        let recipe = json!([
            {"type": "mkdir_p", "path": {"base": "var", "path": "cayley"}, "guards": [guard]},
            {"type": "run", "command": {"base": "bin", "path": "cayley"}, "guards": [guard],
             "args": ["init", "--config={{etc}}/cayley.yml"]}
        ]);
        return (steps == &recipe).then(|| vec![notice(concat!(
            "$ cp -n /opt/bru/etc/cayley.yml \"$HOME/cayley.yml\"\n",
            "# Set store.address in the copy to an unused absolute path in a directory you own.\n",
            "$ /opt/bru/opt/cayley/bin/cayley init --config=\"$HOME/cayley.yml\"\n",
            "# Use the same config when starting Cayley."
        ))]);
    }
    if name == "kafka" {
        return (steps == &kafka_recipe()).then(|| vec![notice(concat!(
            "$ cp -n /opt/bru/etc/kafka/server.properties \"$HOME/kafka-server.properties\"\n",
            "# Set log.dirs and any metadata.log.dir in the copy to new, writable directories.\n",
            "$ export LOG_DIR=\"$HOME/kafka-logs\"\n",
            "$ id=$(/opt/bru/opt/kafka/bin/kafka-storage random-uuid)\n",
            "$ /opt/bru/opt/kafka/bin/kafka-storage format --standalone -t \"$id\" -c \"$HOME/kafka-server.properties\"\n",
            "# Use the same config when starting Kafka."
        ))]);
    }

    if name == "mariadb" && steps == &mariadb_dedicated_recipe() {
        return Some(vec![notice(concat!(
            "# To initialize a new MariaDB database, run this as its owner.\n",
            "$ /opt/bru/opt/mariadb/bin/mariadb-install-db --no-defaults --basedir=/opt/bru/opt/mariadb --datadir=\"$HOME/mariadb-data\"\n",
            "# Start the server with the same data directory and --bind-address=127.0.0.1 for local access.\n",
            "# For custom settings, copy /opt/bru/etc/mariadb/my.cnf and set !includedir to an existing directory you control.\n",
            "# Select the copy with --defaults-file as the first option."
        ))]);
    }

    let mut notices = Vec::new();
    let (command, args) = match mysql_family(name)? {
        "mysql" if steps == &json!([mysql_initialize("mysql_initialize")]) => {
            ("mysqld", " --initialize")
        }
        "percona-server"
            if steps
                == &json!([
                    {"type": "warn", "message": "A system my.cnf may interfere with a Homebrew-built server starting correctly.",
                     "guards": [{"path": "/etc/{my.cnf,mysql/my.cnf}", "condition": "if_exists", "id": "1"}]},
                    mysql_initialize("mysql_initialize")
                ]) =>
        {
            notices.push(notice("# If /etc/my.cnf or /etc/mysql/my.cnf is present, use an explicit --defaults-file to start Percona Server."));
            ("mysqld", " --initialize")
        }
        "mariadb" if mariadb_recipe(name, metadata) => {
            let command = if name == "mariadb@10.6" {
                "mysql_install_db"
            } else {
                "mariadb-install-db"
            };
            (command, "")
        }
        _ => return None,
    };
    notices.push(notice(format!(
        "$ /opt/bru/opt/{name}/bin/{command} --no-defaults{args} --basedir=/opt/bru/opt/{name} --datadir=\"$HOME/{name}-data\"\n\
         # Run as the database owner and use the same data directory when starting the server.\n\
         # If /etc/my.cnf is for another server, point --defaults-file at your {name} config."
    )));
    Some(notices)
}

fn reviewed_file(path: &Path, digest: &str) -> Result<Vec<u8>> {
    if fs::symlink_metadata(path)?.is_file() && path.canonicalize()? == path {
        let bytes = fs::read(path)?;
        if hash(&bytes) == digest {
            return Ok(bytes);
        }
    }
    Err("reviewed bottle file has changed".into())
}

pub(super) fn stage_defaults(name: &str, metadata: &Value, root: &Path) -> Result<()> {
    if name == "mariadb" && metadata["post_install_steps"] == mariadb_dedicated_recipe() {
        reviewed_file(&root.join("etc/mariadb/my.cnf"), MARIADB_DEDICATED_CONFIG)
            .map_err(|error| format!("{name}: MariaDB defaults require review: {error}"))?;
        return Ok(());
    }
    if !mariadb_recipe(name, metadata) {
        return Ok(());
    }
    let bin = root.join("bin");
    let legacy = bin.join("rcmysql");
    if fs::symlink_metadata(root.join("etc/init.d/mysql"))
        .is_err_and(|error| error.kind() == std::io::ErrorKind::NotFound)
        && fs::read_link(&legacy)
            .is_ok_and(|target| target == Path::new("../../../../etc/init.d/mysql"))
    {
        // Some older bottles omit the Init script while keeping the equivalent server script.
        let server = root.join("support-files/mysql.server");
        if bin.canonicalize()? != bin
            || server.canonicalize()? != server
            || !fs::symlink_metadata(&server)
                .is_ok_and(|info| info.is_file() && info.permissions().mode() & 0o111 != 0)
        {
            return Err("invalid packaged MariaDB server script".into());
        }
        fs::remove_file(&legacy)?;
        symlink("../support-files/mysql.server", legacy)?;
    }
    let config = root.join("etc/my.cnf");
    let sample = root.join("etc/my.cnf.default");
    if let Err(error) = fs::symlink_metadata(&sample) {
        return if error.kind() == std::io::ErrorKind::NotFound {
            Ok(())
        } else {
            Err(error.into())
        };
    }
    // The publisher uses .default for its upgrade copy. Fold the bottle's
    // localhost setting into my.cnf before its user-managed includes.
    let read = |path, digest| {
        reviewed_file(path, digest)
            .map_err(|error| format!("{name}: MariaDB defaults require review: {error}"))
    };
    let mut merged = read(&sample, MARIADB_LOCALHOST)?;
    merged.push(b'\n');
    merged.extend(read(&config, MARIADB_CONFIG)?);
    fs::write(&config, merged)?;
    fs::remove_file(&sample)?;
    Ok(())
}

pub(super) fn verify(name: &str, metadata: &Value, root: &Path) -> Result<()> {
    if name != "kafka" || metadata["post_install_steps"] != kafka_recipe() {
        return Ok(());
    }
    let script = root.join("libexec/post-install");
    reviewed_file(&script, KAFKA_SCRIPT)
        .map_err(|error| format!("kafka: post-install script requires review: {error}"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn data_store_substitutions_require_the_reviewed_recipe_and_formula() {
        let steps = json!({"post_install_steps": [mysql_initialize("mysql_initialize")]});
        assert!(reviewed("mysql@8.4", &steps).is_some());
        assert!(reviewed("mysql@8.4.1", &steps).is_none());
        assert!(reviewed("mariadb", &steps).is_none());
        assert!(reviewed("percona-server", &steps).is_none());

        let mut kafka = json!({"post_install_steps": kafka_recipe()});
        assert!(reviewed("kafka", &kafka).is_some());
        assert!(reviewed("other-kafka", &kafka).is_none());
        let root = tempfile::tempdir().unwrap();
        let path = root.path().canonicalize().unwrap();
        fs::create_dir(path.join("libexec")).unwrap();
        fs::write(path.join("libexec/post-install"), "#!/bin/sh\nexit 0\n").unwrap();
        assert!(verify("kafka", &kafka, &path).is_err());
        kafka["post_install_steps"][1]["args"] = json!(["--extra"]);
        assert!(reviewed("kafka", &kafka).is_none());
    }

    #[test]
    fn mariadb_config_preserves_localhost_and_reserves_default_suffix_for_publication() {
        let metadata = json!({"post_install_steps": [mysql_initialize("mariadb_install_db")]});
        let root = tempfile::tempdir().unwrap();
        let path = root.path().canonicalize().unwrap();
        fs::create_dir(path.join("etc")).unwrap();
        let config = path.join("etc/my.cnf");
        let sample = path.join("etc/my.cnf.default");
        let mariadb = "#\n# This group is read both by the client and the server\n# use it for options that affect everything\n#\n[client-server]\n\n#\n# include *.cnf from the config directory\n#\n!includedir @@HOMEBREW_PREFIX@@/etc/my.cnf.d\n\n";
        let localhost = "# Default Homebrew MySQL server config\n[mysqld]\n# Only allow connections from localhost\nbind-address = 127.0.0.1\n";
        fs::write(&config, mariadb).unwrap();
        fs::write(&sample, "different sample").unwrap();
        assert!(stage_defaults("mariadb", &metadata, &path).is_err());
        assert_eq!(fs::read_to_string(&config).unwrap(), mariadb);
        fs::write(&sample, localhost).unwrap();
        stage_defaults("mariadb", &metadata, &path).unwrap();
        assert_eq!(
            fs::read_to_string(&config).unwrap(),
            format!("{localhost}\n{mariadb}")
        );
        assert!(!sample.exists());
    }

    #[test]
    fn mariadb_dedicated_config_keeps_localhost_and_replaces_migration_with_a_notice() {
        let mut metadata = json!({"post_install_steps": mariadb_dedicated_recipe()});
        let steps = reviewed("mariadb", &metadata).unwrap();
        assert!(matches!(steps.as_slice(), [PostInstallStep {
            action: StepAction::Warn { .. }, guards,
        }] if guards.is_empty()));
        assert!(reviewed("mariadb@12.3", &metadata).is_none());

        let root = tempfile::tempdir().unwrap();
        let path = root.path().canonicalize().unwrap();
        fs::create_dir_all(path.join("etc/mariadb")).unwrap();
        let config = path.join("etc/mariadb/my.cnf");
        let localhost = "# Default Homebrew MariaDB server config\n[mysqld]\n# Only allow connections from localhost\nbind-address = 127.0.0.1\n\n# Include *.cnf from the config directory\n!includedir @@HOMEBREW_PREFIX@@/etc/mariadb/my.cnf.d\n";
        fs::write(&config, localhost).unwrap();
        stage_defaults("mariadb", &metadata, &path).unwrap();
        assert_eq!(fs::read_to_string(&config).unwrap(), localhost);
        fs::write(&config, localhost.replace("127.0.0.1", "*")).unwrap();
        assert!(stage_defaults("mariadb", &metadata, &path).is_err());

        metadata["post_install_steps"][3]["content"] = json!("[mysqld]\nbind-address = ::\n");
        assert!(crate::preparation::hooks::validate("mariadb", &metadata).is_err());
    }

    #[test]
    fn mariadb_uses_the_packaged_server_script_when_init_alias_is_dangling() {
        let metadata = json!({"post_install_steps": [mysql_initialize("mariadb_install_db")]});
        let root = tempfile::tempdir().unwrap();
        let path = root.path().canonicalize().unwrap();
        fs::create_dir(path.join("bin")).unwrap();
        fs::create_dir(path.join("support-files")).unwrap();
        let server = path.join("support-files/mysql.server");
        fs::write(&server, "#!/bin/sh\n").unwrap();
        fs::set_permissions(&server, fs::Permissions::from_mode(0o755)).unwrap();
        let legacy = path.join("bin/rcmysql");
        symlink("../../../../etc/init.d/mysql", &legacy).unwrap();
        stage_defaults("mariadb@10.6", &metadata, &path).unwrap();
        assert_eq!(legacy.canonicalize().unwrap(), server);
    }
}
