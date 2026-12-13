use crate::{
    Result,
    go::{COMPILER, versioned_package},
};
use serde_json::Value;
use std::{ffi::OsString, os::unix::process::CommandExt, process::Command};

fn requested_package(args: &[OsString]) -> Option<&str> {
    let [verb, spec] = args else { return None };
    if verb != "install" {
        return None;
    }
    let spec = spec.to_str()?;
    versioned_package(spec).map(|_| spec)
}

fn standard_install_environment() -> bool {
    if std::env::var_os("GOBIN").is_some() {
        return false;
    }
    let output = Command::new(COMPILER)
        .env("GOTOOLCHAIN", "local")
        .args([
            "env",
            "-json",
            "GOBIN",
            "GOOS",
            "GOARCH",
            "GOHOSTOS",
            "GOHOSTARCH",
            "GOFLAGS",
            "GOPROXY",
            "GOPRIVATE",
            "GONOPROXY",
            "GONOSUMDB",
            "GOSUMDB",
        ])
        .output();
    let Ok(output) = output else {
        return false;
    };
    if !output.status.success() {
        return false;
    }
    let Ok(env) = serde_json::from_slice::<Value>(&output.stdout) else {
        return false;
    };
    env["GOOS"] == env["GOHOSTOS"]
        && env["GOARCH"] == env["GOHOSTARCH"]
        && env["GOPROXY"] == "https://proxy.golang.org,direct"
        && env["GOSUMDB"] == "sum.golang.org"
        && ["GOBIN", "GOFLAGS", "GOPRIVATE", "GONOPROXY", "GONOSUMDB"]
            .iter()
            .all(|key| env[key] == "")
}

pub(super) fn run(args: Vec<OsString>) -> Result<()> {
    if let Some(spec) = requested_package(&args).filter(|_| standard_install_environment()) {
        super::require_normal_user()?;
        let reply = super::request("bottle-install", &format!("go:{spec}"))?;
        println!(
            "{}",
            reply["result"]
                .as_str()
                .ok_or("invalid Go installation reply")?
        );
        return Ok(());
    }
    let error = Command::new(COMPILER).args(args).exec();
    Err(format!("cannot launch Go: {error}").into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_single_versioned_remote_commands_are_candidates() {
        let request = |words: &[&str]| {
            let args = words.iter().map(OsString::from).collect::<Vec<_>>();
            requested_package(&args).map(str::to_owned)
        };
        assert_eq!(
            request(&["install", "golang.org/x/tools/gopls@latest"]).as_deref(),
            Some("golang.org/x/tools/gopls@latest")
        );
        for words in [
            &["install", "./cmd/tool"][..],
            &["install", "./cmd/tool@latest"],
            &["install", "golang.org/x/tools/gopls"],
            &["install", "example.com/...@latest"],
            &["install", "-n", "example.com/tool@latest"],
            &["install", "foo@latest"],
            &["install", "a.example/tool@latest", "a.example/other@latest"],
            &["run", "a.example/tool@latest"],
        ] {
            assert_eq!(request(words), None, "{words:?}");
        }
    }
}
