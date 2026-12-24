//! Exact Homebrew recipes implemented without executing programs from a bottle.
//! Keep mutable service data and user caches outside immutable generations.
use super::Result;
use serde_json::Value;
use std::{
    fs,
    io::Write,
    os::unix::fs::{OpenOptionsExt, symlink},
    path::Path,
    process::Command,
    sync::LazyLock,
};
use zb_core::{PostInstallStep, StepAction};

static RECIPES: LazyLock<Value> = LazyLock::new(|| {
    serde_json::from_str(include_str!(
        "../../preparation/core-post-install/recipes.json"
    ))
    .expect("reviewed core recipes")
});

pub(super) fn steps(name: &str, metadata: &Value) -> Result<Option<Vec<PostInstallStep>>> {
    let Some(recipe) = RECIPES.get(name) else {
        return Ok(None);
    };
    if metadata["post_install_steps"] != *recipe {
        return Err("post-install recipe changed; review required".into());
    }
    let message = match name {
        // These exact recipes are guarded by on_linux in the source formula.
        "mono" | "neovide" if cfg!(target_os = "macos") => return Ok(Some(vec![])),
        "abricate" => "# The bundled databases are read-only. Database initialization requires a writable user copy.".into(),
        "bareos-client" => concat!(
            "# Before starting Bareos, configure bareos-fd and bconsole from the templates in\n",
            "# /opt/bru/opt/bareos-client/lib/bareos/defaultconfigs and give the service account\n",
            "# a private writable working directory at /var/lib/bareos."
        ).into(),
        "cfengine" => concat!(
            "# Prepare /var/cfengine as the service owner before starting CFEngine.\n",
            "# Use mode 0700 for inputs, outputs, ppkeys and plugins, 0750 for state and 0755 for modules."
        ).into(),
        "container" => concat!(
            "# Stop any running container service before upgrading. Restart it after installation.\n",
            "$ container system start\n$ container system kernel set --recommended"
        ).into(),
        "cracklib" => concat!(
            "# Have the administrator provision /var/cracklib for the dictionary owner. As that owner, run\n",
            "$ /opt/bru/opt/cracklib/bin/cracklib-packer /var/cracklib/cracklib-words < /opt/bru/opt/cracklib/share/cracklib-words-*"
        ).into(),
        "dsda-doom" => "$ dsda-doom -iwad /path/to/game.wad  # use a WAD you own".into(),
        "emscripten" => "$ export EM_CACHE=\"$HOME/Library/Caches/emscripten\"  # use a writable compiler cache".into(),
        "ghc" | "ghc@9.10" | "ghc@9.12" => format!(
            "# Build a private package database before using this compiler. Keep GHC_PACKAGE_PATH set for this session.\n\
             $ export GHC_PACKAGE_PATH=\"$(/opt/bru/opt/{name}/libexec/bru-package-db)\""
        ),
        "janet" => concat!(
            "# To bootstrap JPM into your account, copy its source to a writable directory first.\n",
            "$ mkdir -p \"$HOME/.local/lib/janet\"\n",
            "$ work=$(mktemp -d) && cp -R /opt/bru/opt/janet/libexec/jpm \"$work/jpm\" && cd \"$work/jpm\"\n",
            "$ PREFIX=\"$HOME/.local\" JANET_MODPATH=\"$HOME/.local/lib/janet\" janet bootstrap.janet"
        ).into(),
        "jnethack" | "nethack" => format!(
            "# Give the player a private writable /var/games/{name} directory. As the player, run\n\
             $ cd /var/games/{name} && mkdir -p save && touch xlogfile logfile perm record save/.keepme"
        ),
        "macvim" | "morpheus" => "# IrnBru re-signs and verifies the relocated app bundle locally.".into(),
        "minimal-racket" => "$ raco setup --user  # compile user collections outside the read-only installation".into(),
        "rpm" => concat!(
            "# To initialize a personal RPM database, use the same --dbpath for subsequent commands.\n",
            "$ mkdir -p \"$HOME/.rpmdb\"\n$ rpmdb --dbpath \"$HOME/.rpmdb\" --initdb"
        ).into(),
        "tzdb" => "# The system time zone is unchanged. Set TZ explicitly to select another zone.".into(),
        _ => return Err("missing reviewed recipe handler".into()),
    };
    Ok(Some(vec![PostInstallStep {
        guards: vec![],
        action: StepAction::Warn { message },
    }]))
}

fn directory(path: &Path) -> Result<()> {
    if path.canonicalize()? != path || !fs::symlink_metadata(path)?.is_dir() {
        return Err(format!("redirected preparation directory: {}", path.display()).into());
    }
    Ok(())
}

fn create(root: &Path, relative: &str, contents: &str, mode: u32) -> Result<()> {
    let path = root.join(relative);
    directory(path.parent().unwrap())?;
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(mode)
        .open(path)?;
    file.write_all(contents.as_bytes())?;
    Ok(())
}

pub(super) fn stage(name: &str, root: &Path) -> Result<()> {
    match name {
        "emscripten" => create(
            root,
            "libexec/.emscripten",
            concat!(
                "LLVM_ROOT = '/opt/bru/opt/emscripten/libexec/llvm/bin'\n",
                "BINARYEN_ROOT = '/opt/bru/opt/emscripten/libexec/binaryen'\n",
                "NODE_JS = '/opt/bru/opt/node/bin/node'\n",
            ),
            0o644,
        )?,
        "container" => {
            // The CLI discovers plugins relative to argv[0]. Keep the launch
            // path inside the keg instead of publishing shared libexec links.
            directory(&root.join("bin"))?;
            directory(&root.join("libexec/container/plugins"))?;
            let plugins = root.join("libexec/container-plugins");
            if fs::read_link(&plugins)? != Path::new("../../../../libexec/container-plugins") {
                return Err("unreviewed container plugin link".into());
            }
            fs::remove_file(&plugins)?;
            fs::create_dir(&plugins)?;
            let private = root.join("libexec/cli");
            fs::create_dir(&private)?;
            fs::create_dir(private.join("bin"))?;
            fs::create_dir(private.join("libexec"))?;
            for item in ["container", "container-plugins"] {
                symlink(format!("../../{item}"), private.join("libexec").join(item))?;
            }
            for tool in ["container", "container-apiserver"] {
                let path = format!("bin/{tool}");
                if !fs::symlink_metadata(root.join(&path))?.is_file() {
                    return Err("invalid container executable".into());
                }
                fs::rename(root.join(&path), private.join(&path))?;
                create(
                    root,
                    &path,
                    &format!("#!/bin/sh\nexec /opt/bru/opt/container/libexec/cli/{path} \"$@\"\n"),
                    0o755,
                )?;
            }
        }
        "ghc" | "ghc@9.10" | "ghc@9.12" => {
            // Homebrew removes the binary package cache before bottling. Never
            // run ghc-pkg as the installer or make its database user-writable.
            let libexec = root.join("libexec");
            if !libexec.try_exists()? {
                fs::create_dir(&libexec)?;
            }
            create(
                root,
                "libexec/bru-package-db",
                &include_str!("ghc-db.sh").replace("@GHC@", name),
                0o755,
            )?;
        }
        _ => {}
    }
    Ok(())
}

pub(super) fn sign_bundle(name: &str, root: &Path) -> Result<()> {
    let bundle = match name {
        "macvim" => root.join("MacVim.app"),
        "morpheus" => root.join("Morpheus.app"),
        _ => return Ok(()),
    };
    directory(&bundle.join("Contents/MacOS"))?;
    // Relocation already re-signs changed nested binaries. Restore the outer
    // resource seal last, preserving the original application's entitlements.
    for args in [
        &[
            "--force",
            "--sign",
            "-",
            "--preserve-metadata=identifier,entitlements,flags,runtime",
        ][..],
        &["--verify", "--deep", "--strict"][..],
    ] {
        let output = Command::new("/usr/bin/codesign")
            .args(args)
            .arg(&bundle)
            .output()?;
        if !output.status.success() {
            return Err(format!(
                "{name}: codesign failed: {}",
                String::from_utf8_lossy(&output.stderr)
            )
            .into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn reviewed_recipes_reject_added_fields_and_missing_steps() {
        for (name, recipe) in RECIPES.as_object().unwrap() {
            let mut metadata = serde_json::json!({"post_install_steps": recipe});
            let plan = steps(name, &metadata).unwrap().unwrap();
            assert_eq!(plan.is_empty(), matches!(name.as_str(), "mono" | "neovide"));
            assert!(
                plan.iter()
                    .all(|step| matches!(step.action, StepAction::Warn { .. }))
            );
            assert!(steps(name, &Value::Null).is_err());
            metadata["post_install_steps"][0]["unexpected"] = true.into();
            assert!(steps(name, &metadata).is_err(), "{name}");
        }
    }

    #[test]
    fn container_uses_private_plugins_and_preserves_executable_bytes() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        fs::create_dir_all(root.join("libexec/container/plugins")).unwrap();
        fs::create_dir(root.join("bin")).unwrap();
        for tool in ["container", "container-apiserver"] {
            fs::write(root.join("bin").join(tool), tool).unwrap();
        }
        let plugins = root.join("libexec/container-plugins");
        symlink("/tmp", &plugins).unwrap();
        assert!(stage("container", &root).is_err());
        fs::remove_file(&plugins).unwrap();
        symlink("../../../../libexec/container-plugins", &plugins).unwrap();
        stage("container", &root).unwrap();
        assert!(fs::symlink_metadata(plugins).unwrap().is_dir());
        let private = root.join("libexec/cli");
        assert_eq!(
            private
                .join("libexec/container/plugins")
                .canonicalize()
                .unwrap(),
            root.join("libexec/container/plugins")
        );
        for tool in ["container", "container-apiserver"] {
            assert_eq!(
                fs::read_to_string(private.join("bin").join(tool)).unwrap(),
                tool
            );
            assert!(
                fs::read_to_string(root.join("bin").join(tool))
                    .unwrap()
                    .contains("\"$@\"")
            );
        }
    }

    #[test]
    fn compiler_config_cannot_overwrite_existing_or_redirected_files() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let lib = root.join("libexec");
        symlink(&root, &lib).unwrap();
        assert!(stage("emscripten", &root).is_err());
        fs::remove_file(&lib).unwrap();
        fs::create_dir(&lib).unwrap();
        stage("emscripten", &root).unwrap();
        let config = fs::read_to_string(lib.join(".emscripten")).unwrap();
        assert!(config.contains("/opt/bru/opt/node/bin/node"));
        assert!(stage("emscripten", &root).is_err());
    }

    #[test]
    fn ghc_recaches_a_private_copy_with_the_original_package_root() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let lib = root.join("lib/ghc-9.14.1/lib");
        let db = lib.join("package.conf.d");
        fs::create_dir_all(&db).unwrap();
        fs::write(db.join("base.conf"), "import-dirs: ${pkgroot}/base\n").unwrap();
        fs::create_dir(root.join("bin")).unwrap();
        create(&root, "bin/ghc-pkg", "#!/bin/sh\nset -eu\n[ \"$2\" = recache ]\ntouch \"${1#--global-package-db=}/package.cache\"\n", 0o755).unwrap();
        stage("ghc", &root).unwrap();
        let helper = root.join("libexec/bru-package-db");
        assert_ne!(helper.metadata().unwrap().permissions().mode() & 0o111, 0);
        let script = fs::read_to_string(helper)
            .unwrap()
            .replace("/opt/bru/opt/ghc", root.to_str().unwrap());
        let output = Command::new("/bin/sh")
            .arg("-c")
            .arg(script)
            .env("HOME", &root)
            .output()
            .unwrap();
        assert!(output.status.success(), "{:?}", output);
        let cache = std::path::PathBuf::from(String::from_utf8(output.stdout).unwrap().trim());
        assert!(cache.starts_with(root.join("Library/Caches/IrnBru")));
        assert!(cache.join("package.cache").is_file());
        assert!(!db.join("package.cache").exists());
        assert_eq!(
            fs::read_to_string(cache.join("base.conf")).unwrap(),
            format!("import-dirs: {}/base\n", lib.display())
        );
    }

    #[test]
    fn signs_and_verifies_an_app_without_running_it() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let contents = root.join("Morpheus.app/Contents");
        fs::create_dir_all(contents.join("MacOS")).unwrap();
        fs::write(
            contents.join("Info.plist"),
            r#"<plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>Fixture</string>
        <key>CFBundleIdentifier</key><string>test.irnbru.fixture</string>
        <key>CFBundlePackageType</key><string>APPL</string></dict></plist>"#,
        )
        .unwrap();
        fs::copy("/usr/bin/true", contents.join("MacOS/Fixture")).unwrap();
        sign_bundle("morpheus", &root).unwrap();
        assert!(contents.join("_CodeSignature/CodeResources").is_file());
        symlink(root.join("Morpheus.app"), root.join("MacVim.app")).unwrap();
        assert!(sign_bundle("macvim", &root).is_err());
    }
}
