//! Keep the bottle's packaged defaults and defer the reviewed runtime writes.
use super::{Result, fs, hash};
use serde_json::{Value, json};
use std::path::Path;
use zb_core::{PostInstallStep, StepAction};

const KAFKA_SCRIPT: &str = "4e2bfba87ee2a3fe15ad9437ded268d5f4b06b7623baa5c50b0b05a3cc904de6";

fn notice(message: impl Into<String>) -> PostInstallStep {
    PostInstallStep {
        guards: vec![],
        action: StepAction::Warn { message: message.into() },
    }
}

fn mysql_recipe(using: &str) -> Value {
    json!({"type": "init_data_dir", "path": {"base": "var", "path": "mysql"}, "using": using})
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
        let guard = json!({"base": "var", "path": "cayley", "condition": "unless_exists", "id": "1"});
        let recipe = json!([
            {"type": "mkdir_p", "path": {"base": "var", "path": "cayley"}, "guards": [guard]},
            {"type": "run", "command": {"base": "bin", "path": "cayley"}, "guards": [guard],
             "args": ["init", "--config={{etc}}/cayley.yml"]}
        ]);
        return (steps == &recipe).then(|| vec![notice(concat!(
            "For a new Cayley store, copy /opt/bru/etc/cayley.yml to a file you own. Set store.address to an ",
            "unused absolute path in a directory you own. Run /opt/bru/opt/cayley/bin/cayley init --config=PATH ",
            "with your copied config and use that file to start Cayley."
        ))]);
    }
    if name == "kafka" {
        return (steps == &kafka_recipe()).then(|| vec![notice(concat!(
            "For a new standalone Kafka cluster, copy /opt/bru/etc/kafka/server.properties to a file you own. ",
            "Set log.dirs and any metadata.log.dir to new directories you can write. Set LOG_DIR to a directory ",
            "you can write for application logs. Run /opt/bru/opt/kafka/bin/kafka-storage random-uuid, then run ",
            "/opt/bru/opt/kafka/bin/kafka-storage format --standalone -t ID -c PATH with the ID and your copied config. ",
            "Use that config when starting Kafka."
        ))]);
    }

    let family = if let Some((family, version)) = name.split_once('@') {
        let (major, minor) = version.split_once('.')?;
        if [major, minor].iter().any(|part| part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit())) {
            return None;
        }
        family
    } else {
        name
    };
    let mut notices = Vec::new();
    let using = match family {
        "mysql" if steps == &json!([mysql_recipe("mysql_initialize")]) => "mysqld",
        "percona-server" if steps == &json!([
            {"type": "warn", "message": "A system my.cnf may interfere with a Homebrew-built server starting correctly.",
             "guards": [{"path": "/etc/{my.cnf,mysql/my.cnf}", "condition": "if_exists", "id": "1"}]},
            mysql_recipe("mysql_initialize")
        ]) => {
            notices.push(notice("A system /etc/my.cnf or /etc/mysql/my.cnf may interfere with Percona Server startup. Use an explicit --defaults-file when starting the server."));
            "mysqld"
        }
        "mariadb" if steps == &json!([mysql_recipe("mariadb_install_db")]) => "mariadb-install-db",
        _ => return None,
    };
    let args = if using == "mysqld" {
        "--initialize".into()
    } else {
        format!("--basedir=/opt/bru/opt/{name}")
    };
    notices.push(notice(format!(
        "For a new database, run /opt/bru/opt/{name}/bin/{using} --defaults-file=/opt/bru/etc/my.cnf \
         {args} --datadir=\"$HOME/{name}-data\" as the database owner. Use the same data directory when starting the server."
    )));
    Some(notices)
}

pub(super) fn verify(name: &str, metadata: &Value, root: &Path) -> Result<()> {
    if name != "kafka" || metadata["post_install_steps"] != kafka_recipe() {
        return Ok(());
    }
    let script = root.join("libexec/post-install");
    if !fs::symlink_metadata(&script).is_ok_and(|info| info.is_file())
        || script.canonicalize()? != script
        || hash(&fs::read(&script)?) != KAFKA_SCRIPT
    {
        return Err("kafka: post-install script changed; review required".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn data_store_substitutions_require_the_reviewed_recipe_and_formula() {
        let steps = json!({"post_install_steps": [mysql_recipe("mysql_initialize")]});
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
}
