//! Generic isolated steps. Script authority comes only from reviewed, exact-content exemptions.
use super::{Result, hash};
use std::{fs, os::unix::fs::MetadataExt, path::Path};
use zb_core::{PostInstallStep, StepAction};

pub(super) fn postgresql_links(name: &str, metadata: &serde_json::Value) -> bool {
    let Some(major) = name.strip_prefix("postgresql@").filter(|major| {
        !major.is_empty() && major.bytes().all(|b| b.is_ascii_digit())
    }) else { return false; };
    if metadata["keg_only"] != true || !metadata["versions"]["stable"].as_str()
        .is_some_and(|version| version.split('.').next() == Some(major)) {
        return false;
    }
    let Some(steps) = metadata["post_install_steps"].as_array() else { return false; };
    let links = steps.iter().filter(|step| is_public_link(step)).collect::<Vec<_>>();
    let mut expected = ["include", "lib", "share"].map(|dir| serde_json::json!({
        "type": "link_dir", "source": {"base": "prefix", "path": format!("{dir}/postgresql")},
        "target": {"base": "homebrew_prefix", "path": format!("{dir}/{{{{formula_name}}}}")}
    })).to_vec();
    expected.push(serde_json::json!({
        "type": "link_children", "source": {"base": "prefix", "path": "bin"},
        "target": {"base": "homebrew_prefix", "path": "bin"}, "suffix": "-{{version.major}}"
    }));
    links == expected.iter().collect::<Vec<_>>()
}

fn is_public_link(step: &serde_json::Value) -> bool {
    matches!(step["type"].as_str(), Some("link_dir" | "link_children"))
}

fn ruby_dylib_step() -> serde_json::Value {
    serde_json::json!({
        "type": "change_dylib_id", "source": {"base": "prefix", "path": "lib/libruby.dylib"},
        "id": "{{HOMEBREW_PREFIX}}/opt/ruby@{{version.major_minor}}/lib/libruby.{{version.major_minor}}.dylib",
        "resolve_source": true, "guards": [
            {"condition": "on", "value": "macos", "id": "1"},
            {"condition": "if_exists", "base": "homebrew_prefix", "id": "2",
             "path": "opt/ruby@{{version.major_minor}}/lib/libruby.{{version.major_minor}}.dylib"}
        ]
    })
}

fn ruby_cleanup_step() -> serde_json::Value {
    serde_json::json!({"type": "remove", "recursive": true, "paths": [
        {"path": "{{HOMEBREW_PREFIX}}/lib/ruby/gems/{{version.major_minor}}.0/gems/bundler-*"}
    ]})
}

pub(super) fn prepare_ruby_dylib(metadata: &serde_json::Value, root: &Path) -> Result<()> {
    if !metadata["post_install_steps"].as_array().is_some_and(|steps| steps.contains(&ruby_dylib_step())) {
        return Ok(());
    }
    let mut version = metadata["versions"]["stable"].as_str().ok_or("missing Ruby version")?.split('.');
    let major = version.next().unwrap_or_default();
    let minor = version.next().unwrap_or_default();
    if [major, minor].iter().any(|part| part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit())) {
        return Err("invalid Ruby major.minor version".into());
    }
    patch_ruby_dylib(root, &Path::new(crate::PREFIX).join("opt"), &format!("{major}.{minor}"))
}

fn patch_ruby_dylib(root: &Path, opt: &Path, version: &str) -> Result<()> {
    let installed = opt.join(format!("ruby@{version}/lib/libruby.{version}.dylib"));
    // Match Homebrew's guard by inspecting the active library's existence only.
    match fs::metadata(&installed) {
        Ok(info) if info.is_file() => {}
        Ok(_) => return Err("active versioned Ruby library is not a file".into()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error.into()),
    }
    let lib = root.join("lib");
    let source = lib.join("libruby.dylib").canonicalize()?;
    if lib.canonicalize()? != lib || source.parent() != Some(lib.as_path()) {
        return Err("Ruby dylib resolves outside its staged library directory".into());
    }
    let info = fs::metadata(&source)?;
    if !info.is_file() || info.nlink() != 1 {
        return Err("staged Ruby dylib must be a private regular file".into());
    }
    zb_io::extraction::patch::macos::set_install_name(&source, installed.to_str().ok_or("invalid Ruby install name")?)?;
    Ok(())
}

pub(super) fn context(
    name: &str,
    version: &str,
    root: &Path,
) -> zb_io::installer::post_install::PostInstallContext {
    zb_io::installer::post_install::PostInstallContext {
        prefix: root.into(),
        cellar: root.into(),
        keg: root.into(),
        temp: root.join(".scratch"),
        cache: root.join(".cache"),
        name: name.into(),
        version: version.split('_').next().unwrap().into(),
    }
}

fn is_fontconfig_cache_recipe(steps: &serde_json::Value) -> bool {
    use serde_json::json;
    let command = json!({"base": "bin", "path": "fc-cache"});
    steps == &json!([{
        "type": "run", "command": command, "args": ["--force", "--really-force", "--verbose"]
    }]) || steps == &json!([
        {"type": "remove", "paths": [{"base": "var", "path": "cache/fontconfig/*.cache-*"}]},
        {"type": "run", "command": command, "args": ["--verbose"]}
    ])
}

pub(super) fn validate(name: &str, metadata: &serde_json::Value) -> Result<Vec<PostInstallStep>> {
    validate_recipe(name, metadata).map_err(|error| format!("{name}: {error}").into())
}

fn validate_recipe(name: &str, metadata: &serde_json::Value) -> Result<Vec<PostInstallStep>> {
    if let Some(steps) = super::reviewed_hooks::steps(name, metadata)? {
        return Ok(steps);
    }
    if let Some(steps) = super::data_stores::reviewed(name, metadata) {
        return Ok(steps);
    }
    if let Some(message) = super::manual_services::notice(name, metadata)? {
        return Ok(vec![PostInstallStep { guards: vec![], action: StepAction::Warn { message: message.into() } }]);
    }
    if super::documentation::reviewed(name, metadata).is_some() {
        if name == "texinfo" { return Ok(vec![]); }
        return Ok(vec![PostInstallStep { guards: vec![], action: StepAction::Warn {
            message: "$ export XML_CATALOG_FILES=/opt/bru/etc/xml/catalog  # for XML tools that need DocBook".into(),
        }}]);
    }
    if let Some(version) = super::legacy_python::reviewed(name, metadata) {
        return Ok(vec![
            serde_json::from_value(serde_json::json!({
                "type": "set_permissions", "permissions": "u+w", "non_recursive": true,
                "paths": [{"base": "frameworks", "path": format!("Python.framework/Versions/{version}/lib/python{version}/venv/scripts/**/*")}]
            }))?,
            PostInstallStep { guards: vec![], action: StepAction::Warn {
                message: format!("$ /opt/bru/opt/{name}/bin/python{version} -m venv .venv\n$ source .venv/bin/activate\n# pip, setuptools and wheel are included."),
            }},
        ]);
    }
    if super::php::reviewed(name, metadata) {
        return Ok(vec![PostInstallStep { guards: vec![], action: StepAction::Warn {
            message: format!("$ /opt/bru/opt/{name}/bin/pear config-show\n# Set writable paths in your PEAR config before installing packages or refreshing channels."),
        }}]);
    }
    if name == "dbus" && metadata["post_install_steps"] == serde_json::json!([{
        "type": "run", "command": {"base": "bin", "path": "dbus-uuidgen"},
        "args": ["--ensure={{var}}/lib/dbus/machine-id"]
    }]) {
        return Ok(vec![PostInstallStep { guards: vec![], action: StepAction::Warn {
            message: concat!(
                "$ launchctl bootstrap gui/$(id -u) /opt/bru/opt/dbus/org.freedesktop.dbus-session.plist\n",
                "\n# For a system bus, prepare /var/run/dbus and install the supplied daemon plist first.\n",
                "$ sudo launchctl bootstrap system /Library/LaunchDaemons/org.freedesktop.dbus-system.plist"
            ).into(),
        }}]);
    }
    if name == "rustup" {
        let recipe: serde_json::Value = serde_json::from_str(include_str!("../../preparation/rustup.json"))?;
        if metadata["post_install_steps"] != recipe { return Err("unreviewed rustup installation recipe".into()); }
        return Ok(vec![PostInstallStep { guards: vec![], action: StepAction::Warn {
            message: "# Bru publishes launchers for rustup and the Rust toolchain commands.".into(),
        }}]);
    }
    if matches!(name, "gdk-pixbuf" | "librsvg" | "webp-pixbuf-loader") && metadata["post_install_steps"] == serde_json::json!([{
        "type": "gdk_pixbuf_query_loaders"
    }]) {
        return Ok(vec![PostInstallStep {
            guards: vec![],
            action: StepAction::Warn {
                message: "# The installer will regenerate the shared GdkPixbuf loader cache in a read-only, offline sandbox.".into(),
            },
        }]);
    }
    // Neither delete shared caches nor warm a cache as the preparation user.
    // Fontconfig 2.19 split invalidation and warming into two operations.
    if name == "fontconfig" && is_fontconfig_cache_recipe(&metadata["post_install_steps"]) {
        return Ok(vec![PostInstallStep {
            guards: vec![],
            action: StepAction::Warn {
                message: "$ export FONTCONFIG_PATH=/opt/bru/etc/fonts  # use the supplied config\n# Fontconfig builds your cache on first use.".into(),
            },
        }]);
    }
    let recipe = metadata.get("post_install_steps").cloned().unwrap_or(serde_json::json!([]));
    let publishes_postgresql_links = postgresql_links(name, metadata);
    let mut steps = Vec::new();
    for entry in recipe.as_array().ok_or("expected a post-install step array")? {
        if entry == &serde_json::json!({
            "type": "compile_gsettings_schemas",
            "path": {"base": "homebrew_prefix", "path": "share/glib-2.0/schemas"}
        }) || (name == "glib-networking" && entry == &serde_json::json!({
            "type": "run", "command": {"path": "{{HOMEBREW_PREFIX}}/opt/glib/bin/gio-querymodules"},
            "args": ["{{HOMEBREW_PREFIX}}/lib/gio/modules"]
        })) || entry == &serde_json::json!({
            "type": "gio_querymodules",
            "path": {"base": "homebrew_prefix", "path": "lib/gio/modules"}
        }) || entry == &serde_json::json!({
            "type": "gtk_update_icon_cache",
            "path": {"base": "homebrew_prefix", "path": "share/icons/hicolor"}
        }) || entry == &serde_json::json!({
            "type": "update_mime_database",
            "path": {"base": "homebrew_prefix", "path": "share/mime"}
        }) || entry == &serde_json::json!({
            "type": "update_desktop_database",
            "path": {"base": "homebrew_prefix", "path": "share/applications"}
        }) || (name == "gtk+3" && entry == &serde_json::json!({
            "type": "run", "command": {"base": "bin", "path": "gtk3-update-icon-cache"},
            "args": ["-f", "-t", "{{HOMEBREW_PREFIX}}/share/icons/hicolor"]
        })) {
            continue;
        }
        if name == "gtk+3" && entry == &serde_json::json!({
            "type": "run", "command": {"base": "bin", "path": "gtk-query-immodules-3.0"},
            "stdout_path": {"path": "{{HOMEBREW_PREFIX}}/lib/gtk-3.0/3.0.0/immodules.cache"}
        }) {
            steps.push(PostInstallStep { guards: vec![], action: StepAction::Warn {
                message: "# The installer will generate the GTK 3 input method cache from its sealed modules.".into(),
            }});
            continue;
        }
        if (publishes_postgresql_links && is_public_link(entry)) || (name == "ruby" && entry == &ruby_dylib_step()) {
            continue;
        }
        // These operations affect live user state. Preserve the other keg steps and
        // tell the installing user how to complete setup under their own identity.
        let notice = if entry == &serde_json::json!({"type":"terminate_process","name":"gpg-agent"})
            && name == "gnupg" {
            Some("$ gpgconf --kill gpg-agent  # the next GnuPG command starts a fresh agent".to_owned())
        } else if (name == "postgresql" || name.strip_prefix("postgresql@").is_some_and(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit())))
            && [name, "{{formula_name}}"].into_iter().any(|path| {
                entry == &serde_json::json!({"type":"init_data_dir","using":"postgresql_initdb","path":{"base":"var","path":path}})
            }) {
            let command = if publishes_postgresql_links {
                format!("initdb-{}", name.trim_start_matches("postgresql@"))
            } else if metadata["keg_only"] == false && name == "postgresql" {
                "initdb".into()
            } else {
                format!("/opt/bru/opt/{name}/bin/initdb")
            };
            Some(format!(concat!(
                "$ {command} -D /var/{name}  # new cluster, run as its owner in a writable directory\n",
                "\n# You may prefer to set the locale and encoding explicitly.\n",
                "$ {command} --locale=en_US.UTF-8 -E UTF-8 -D /var/{name}\n",
                "\n# If you don't have a writable directory in /var, use your home directory.\n",
                "$ {command} -D \"$HOME/{name}-data\""
            ), command = command, name = name))
        } else if name == "ruby" && entry == &ruby_cleanup_step() {
            Some("$ gem list bundler --local\n$ gem env home\n# If an older Bundler shadows the bundled version, remove it from a gem home you manage.\n$ gem uninstall bundler -v VERSION --install-dir GEM_HOME".into())
        } else {
            None
        };
        steps.push(match notice {
            Some(message) => PostInstallStep { guards: vec![], action: StepAction::Warn { message } },
            None => serde_json::from_value(entry.clone())?,
        });
    }
    if steps.len() > 256 {
        return Err("too many installation steps".into());
    }
    for (index, step) in steps.iter().enumerate() {
        if matches!(step.action, StepAction::Run { .. }) {
            super::script_exemptions::find(name, step)?;
        } else {
            zb_io::installer::post_install::validate_isolated_steps(
                &context(name, "1", Path::new("/unpublished/keg")),
                std::slice::from_ref(step),
            )
            .map_err(|mut failure| {
                failure.index = index;
                failure.to_string()
            })?;
        }
    }
    Ok(steps)
}

pub(super) fn notices(steps: &[PostInstallStep]) -> Result<Vec<String>> {
    let notices: Vec<_> = steps
        .iter()
        .filter_map(|s| match &s.action {
            StepAction::Warn { message } => Some(message.trim().to_owned()),
            _ => None,
        })
        .collect();
    if notices.len() > 32
        || notices
            .iter()
            .any(|n| n.is_empty() || n.len() > 2048 || n.chars().any(|c| c.is_control() && c != '\n')
                || (n.contains('\n') && !n.split('\n').all(|line| {
                    line.is_empty() || line.starts_with("$ ") || line.starts_with("# ")
                })))
    {
        return Err("preparation notices exceed review limits".into());
    }
    Ok(notices)
}

pub(super) fn prepare_files(
    name: &str,
    version: &str,
    root: &Path,
    steps: &[PostInstallStep],
    script_digest: Option<&str>,
) -> Result<std::collections::HashSet<(u64, u64)>> {
    let mut writable = std::collections::HashSet::new();
    let ctx = context(name, version, root);
    // Check every exemption's bytes before any step executes.
    for step in steps {
        if matches!(step.action, StepAction::Run { .. }) {
            super::script_exemptions::find(name, step)?.verify(root, script_digest.ok_or("Unsigned run step")?)?;
        }
    }
    // Keep each declarative block together so shared existence guards are cached.
    let mut start = 0;
    for (index, step) in steps.iter().enumerate() {
        if matches!(step.action, StepAction::Run { .. }) {
            zb_io::installer::post_install::run_isolated_steps_tracking_modes(&ctx, &steps[start..index], &mut writable)
                .map_err(|e| e.to_string())?;
            super::script_exemptions::find(name, step)?.run(root, script_digest.ok_or("Unsigned run step")?)?;
            start = index + 1;
        }
    }
    zb_io::installer::post_install::run_isolated_steps_tracking_modes(&ctx, &steps[start..], &mut writable)
        .map_err(|e| e.to_string())?;
    Ok(writable)
}

/// Resolve shared configuration inputs from declared dependency snapshots, without modifying them.
pub(super) fn dependency_inputs(
    name: &str,
    version: &str,
    root: &Path,
    steps: &[PostInstallStep],
    dependencies: &[std::path::PathBuf],
) -> Result<()> {
    let declarations: Vec<_> = steps
        .iter()
        .filter(|s| !matches!(s.action, StepAction::Run { .. }))
        .cloned()
        .collect();
    for input in zb_io::installer::post_install::isolated_link_sources(
        &context(name, version, root),
        &declarations,
    )
    .map_err(|e| e.to_string())?
    {
        if fs::symlink_metadata(&input).is_ok() {
            continue;
        }
        let Ok(relative) = input.strip_prefix(root.join("etc")) else {
            continue;
        };
        let mut sources = Vec::new();
        for dependency in dependencies {
            let defaults = if dependency.join("etc").is_dir() { "etc" } else { "etc.example" };
            let candidate = dependency.join(defaults).join(relative);
            if candidate.is_file() {
                if candidate.canonicalize()? != candidate {
                    return Err("redirected dependency configuration".into());
                }
                sources.push(candidate);
            }
        }
        if sources.len() > 1 {
            return Err("ambiguous dependency configuration input".into());
        }
        if let Some(source) = sources.first() {
            let parent = input.parent().ok_or("invalid configuration input")?;
            let mut ancestor = root.to_path_buf();
            for component in parent.strip_prefix(root)?.components() {
                ancestor.push(component);
                if fs::symlink_metadata(&ancestor).is_ok_and(|m| !m.is_dir()) {
                    return Err("redirected configuration destination".into());
                }
            }
            fs::create_dir_all(parent)?;
            // The sandbox permits reading example bytes, including from sealed kegs.
            // macOS fs::copy also requests their extended attributes.
            let mut source = fs::File::open(source)?;
            let mut target = fs::File::create_new(input)?;
            std::io::copy(&mut source, &mut target)?;
        }
    }
    Ok(())
}

// System Keychain enumeration order varies. Preserve an existing keg's byte order
// only when its complete PEM blocks (including multiplicity) match the fresh output.
fn ordered_ca_bundle(fresh: &str, installed: Option<&str>) -> Result<String> {
    fn blocks(bundle: &str) -> Option<Vec<&str>> {
        let mut result = Vec::new();
        let mut remaining = bundle;
        while !remaining.is_empty() {
            let body = remaining.strip_prefix("-----BEGIN CERTIFICATE-----\n")?;
            let (_, tail) = body.split_once("-----END CERTIFICATE-----\n\n")?;
            result.push(&remaining[..remaining.len() - tail.len()]);
            remaining = tail;
        }
        result.sort_unstable();
        (!result.is_empty()).then_some(result)
    }
    let sorted = blocks(fresh).ok_or("unexpected generated CA bundle format")?;
    if let Some(old) = installed {
        if blocks(old).as_ref() == Some(&sorted) {
            return Ok(old.to_owned());
        }
    }
    Ok(sorted.concat())
}

pub(super) fn order_ca_bundle(root: &Path, version: &str) -> Result<()> {
    const BUNDLE: &str = "etc/ca-certificates/cert.pem";
    let output = root.join(BUNDLE);
    if output.canonicalize()? != output || !output.is_file() {
        return Err("invalid generated CA bundle path".into());
    }
    let fresh = fs::read_to_string(&output)?;
    let installed = Path::new("/opt/bru/pkg/ca-certificates").join(version).join(BUNDLE);
    let installed = if installed.exists() { installed } else { Path::new("/opt/bru/pkg/ca-certificates").join(version).join("etc.example/ca-certificates/cert.pem") };
    let previous = if fs::symlink_metadata(&installed)
        .is_ok_and(|m| m.is_file() && m.len() == fresh.len() as u64) {
        Some(fs::read_to_string(installed)?)
    } else {
        None
    };
    fs::write(output, ordered_ca_bundle(&fresh, previous.as_deref())?)?;
    Ok(())
}

/// Bind generated file contents, including machine trust inputs, into generation identity.
pub(super) fn digest(root: &Path, mut tree: super::Manifest) -> Result<String> {
    let path = regex::bytes::Regex::new(&regex::escape(root.to_str().ok_or("invalid staging path")?))?;
    for entry in &mut tree.entries {
        if entry.kind == "file" {
            let bytes = fs::read(root.join(&entry.path))?;
            let normalized = path.replace_all(&bytes, &b"{{IRNBRU_KEG}}"[..]);
            entry.digest = Some(hash(&normalized));
            entry.size = Some(normalized.len() as u64);
        }
    }
    Ok(hash(&serde_json::to_vec(&tree)?))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn openssl_imports_certificate_bytes_without_importing_file_permissions() {
        use std::os::unix::fs::PermissionsExt;
        let job = tempfile::tempdir().unwrap();
        let dep = job.path().canonicalize().unwrap().join("ca-certificates");
        let source = dep.join("etc.example/ca-certificates/cert.pem");
        fs::create_dir_all(source.parent().unwrap()).unwrap();
        fs::write(&source, b"certificate bundle").unwrap();
        fs::set_permissions(&source, fs::Permissions::from_mode(0o555)).unwrap();
        let root = job.path().join("openssl");
        let steps = serde_json::from_str::<Vec<PostInstallStep>>(include_str!(
            "../../tests/fixtures/preparation/openssl@4.json"
        )).unwrap();
        dependency_inputs("openssl@4", "4.1.0", &root, &steps, &[dep]).unwrap();
        let input = root.join("etc/ca-certificates/cert.pem");
        assert_eq!(fs::read(&input).unwrap(), b"certificate bundle");
        assert_eq!(fs::metadata(input).unwrap().permissions().mode() & 0o111, 0);
    }

    #[test]
    fn ca_bundle_order_preserves_existing_receipts_but_not_changed_roots() {
        let cert = |s: &str| format!("-----BEGIN CERTIFICATE-----\n{s}\n-----END CERTIFICATE-----\n\n");
        let (a, b) = (cert("AAA"), cert("BBB"));
        let ab = a.clone() + &b;
        let ba = b.clone() + &a;
        assert_eq!(ordered_ca_bundle(&ab, Some(&ba)).unwrap(), ba);
        assert_eq!(ordered_ca_bundle(&ba, None).unwrap(), ab);
        for different in [a.clone(), a.clone() + &a, ab.clone() + &b, ab.clone() + "# extra"] {
            assert_eq!(ordered_ca_bundle(&ba, Some(&different)).unwrap(), ab);
        }
    }

    #[test]
    fn deferring_user_setup_preserves_keg_steps_and_rejects_changed_targets() {
        for (name, operation) in [
            ("gnupg", serde_json::json!({"type":"terminate_process","name":"gpg-agent"})),
            ("postgresql@16", serde_json::json!({"type":"init_data_dir","using":"postgresql_initdb","path":{"base":"var","path":"postgresql@16"}})),
        ] {
            let mkdir = serde_json::json!({"type":"mkdir_p","path":{"base":"var","path":"log"}});
            let mut recipe = serde_json::json!({"post_install_steps":[mkdir, operation]});
            let steps = validate(name, &recipe).unwrap();
            assert_eq!(steps[0].action.kind(), "mkdir_p");
            assert_eq!(notices(&steps).unwrap().len(), 1);
            recipe["post_install_steps"][1]["sudo"] = serde_json::json!(true);
            assert!(validate(name, &recipe).is_err());
        }
    }

    #[test]
    fn postgresql_accepts_reviewed_links_and_defers_cluster_setup() {
        let steps: serde_json::Value = serde_json::from_str(include_str!(
            "../../tests/fixtures/preparation/postgresql@17.json"
        )).unwrap();
        let mut metadata = serde_json::json!({"keg_only": true, "versions": {"stable": "17.12"}, "post_install_steps": steps});
        let name = "postgresql@17";
        assert!(postgresql_links(name, &metadata));
        let steps = validate(name, &metadata).unwrap();
        assert_eq!(steps.len(), 2);
        assert_eq!(steps[0].action.kind(), "mkdir_p");
        let notices = notices(&steps).unwrap();
        assert!(notices[0].starts_with("$ initdb-17 -D /var/postgresql@17 "));
        assert!(notices[0].contains("\n\n# You may prefer"));
        assert!(notices[0].contains("$HOME/postgresql@17-data"));
        metadata["post_install_steps"][4]["suffix"] = "-other".into();
        assert!(!postgresql_links(name, &metadata));
        assert!(validate(name, &metadata).is_err());
    }

    #[test]
    fn ruby_classifies_only_the_reviewed_cleanup_and_dylib_steps() {
        let steps: serde_json::Value = serde_json::from_str(include_str!(
            "../../tests/fixtures/preparation/ruby.json"
        )).unwrap();
        let mut metadata = serde_json::json!({"versions": {"stable": "4.0.10"}, "post_install_steps": steps});
        let steps = validate("ruby", &metadata).unwrap();
        assert_eq!(steps.len(), 1);
        assert!(notices(&steps).unwrap()[0].contains("gem uninstall bundler"));
        metadata["post_install_steps"][1]["source"]["path"] = "lib/other.dylib".into();
        assert!(validate("ruby", &metadata).is_err());
    }

    #[test]
    fn ruby_dylib_id_changes_only_with_an_active_matching_library() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let lib = root.join("lib");
        fs::create_dir(&lib).unwrap();
        let source = lib.join("libruby.4.0.dylib");
        let code = root.join("library.c");
        fs::write(&code, "int test_ruby_library(void) { return 0; }\n").unwrap();
        let status = std::process::Command::new("/usr/bin/clang")
            .args(["-dynamiclib", "-Wl,-headerpad_max_install_names", "-install_name", "/original/libruby.4.0.dylib"])
            .arg(&code).arg("-o").arg(&source).status().unwrap();
        assert!(status.success());
        std::os::unix::fs::symlink("libruby.4.0.dylib", lib.join("libruby.dylib")).unwrap();
        let opt = root.join("opt");
        let active = opt.join("ruby@4.0/lib/libruby.4.0.dylib");
        let before = fs::read(&source).unwrap();
        patch_ruby_dylib(&root, &opt, "4.0").unwrap();
        assert_eq!(before, fs::read(&source).unwrap());

        fs::create_dir_all(active.parent().unwrap()).unwrap();
        fs::write(&active, b"installed library").unwrap();
        patch_ruby_dylib(&root, &opt, "4.0").unwrap();
        let output = std::process::Command::new("/usr/bin/otool").arg("-D").arg(&source).output().unwrap();
        assert!(output.status.success());
        assert_eq!(String::from_utf8_lossy(&output.stdout).lines().last(), active.to_str());
        assert!(std::process::Command::new("/usr/bin/codesign").arg("--verify").arg(&source).status().unwrap().success());

        fs::remove_file(lib.join("libruby.dylib")).unwrap();
        std::os::unix::fs::symlink(&active, lib.join("libruby.dylib")).unwrap();
        assert!(patch_ruby_dylib(&root, &opt, "4.0").is_err());
        assert_eq!(fs::read(&active).unwrap(), b"installed library");
    }

    #[test]
    fn rejected_dependency_identifies_formula_and_recipe_step() {
        let recipe = serde_json::json!({"post_install_steps": [
            {"type":"mkdir_p","path":{"base":"var","path":"run"}},
            {"type":"terminate_process","name":"gpg-agent","must_succeed":false}
        ]});
        let error = validate("gnupg", &recipe).unwrap_err().to_string();
        assert!(error.starts_with("gnupg: step 2 (terminate_process)"), "{error}");
    }

    #[test]
    fn only_exact_pixbuf_recipes_are_deferred_to_the_installer() {
        let recipe = serde_json::json!({"post_install_steps":[{"type":"gdk_pixbuf_query_loaders"}]});
        for name in ["gdk-pixbuf", "librsvg", "webp-pixbuf-loader"] {
            assert_eq!(notices(&validate(name, &recipe).unwrap()).unwrap().len(), 1);
        }
        assert!(validate("other", &recipe).is_err());
        let changed = serde_json::json!({"post_install_steps":[{"type":"gdk_pixbuf_query_loaders","guards":[]}]});
        assert!(validate("gdk-pixbuf", &changed).is_err());
    }

    #[test]
    fn fontconfig_cache_warmup_becomes_a_review_notice() {
        let recipe = serde_json::json!({"post_install_steps": [{
            "type": "run", "command": {"base": "bin", "path": "fc-cache"},
            "args": ["--force", "--really-force", "--verbose"]
        }]});
        let mut changed = recipe.clone();
        changed["post_install_steps"][0]["env"] = serde_json::json!({"LC_ALL": "C"});
        assert!(validate("fontconfig", &changed).is_err());
        assert!(validate("other", &recipe).is_err());
        let steps = validate("fontconfig", &recipe).unwrap();
        assert_eq!(notices(&steps).unwrap().len(), 1);
        let root = tempfile::tempdir().unwrap();
        prepare_files("fontconfig", "2.18.4", root.path(), &steps, None).unwrap();
    }
    #[test]
    fn fontconfig_cache_removal_is_deferred_only_for_the_exact_recipe() {
        let mut recipe = serde_json::json!({"post_install_steps": [
            {"type":"remove", "paths":[{"base":"var","path":"cache/fontconfig/*.cache-*"}]},
            {"type":"run","command":{"base":"bin","path":"fc-cache"},"args":["--verbose"]}
        ]});
        let steps = validate("fontconfig", &recipe).unwrap();
        assert_eq!(steps.len(), 1);
        assert!(notices(&steps).unwrap()[0].contains("first use"));
        assert!(validate("other", &recipe).is_err());
        let root = tempfile::tempdir().unwrap();
        let cache = root.path().join("var/cache/fontconfig");
        fs::create_dir_all(&cache).unwrap();
        fs::write(cache.join("example.cache-8"), b"keep").unwrap();
        prepare_files("fontconfig", "2.19.0", root.path(), &steps, None).unwrap();
        assert_eq!(fs::read(cache.join("example.cache-8")).unwrap(), b"keep");
        let mut changed = recipe.clone();
        changed["post_install_steps"][0]["paths"][0]["path"] = "cache/*".into();
        assert!(validate("fontconfig", &changed).is_err());
        recipe["post_install_steps"][1]["args"][0] = "--force".into();
        assert!(validate("fontconfig", &recipe).is_err());
    }

    #[test]
    fn real_node_file_recipe_uses_the_generic_runner() {
        let Ok(source) = std::env::var("IRNBRU_NODE_HOOK_FIXTURE") else {
            return;
        };
        let root = Path::new(&source);
        let steps: Vec<PostInstallStep> =
            serde_json::from_str(include_str!("../../tests/fixtures/preparation/node.json")).unwrap();
        prepare_files("node", "1", root, &steps, None).unwrap();
        assert!(root.join("bin/npm").is_file());
        assert!(root.join("bin/npx").is_file());
    }
    #[test]
    fn recipes_are_generic_and_unknown_scripts_fail_closed() {
        let files = serde_json::json!({"post_install_steps":[{"type":"mkdir_p","path":{"base":"var","path":"data"}}]});
        for name in ["node", "openssl@4", "another-formula"] {
            assert!(validate(name, &files).is_ok());
        }
        // Container now has a reviewed plugin layout tied to its complete recipe.
        assert!(validate("container", &files).is_err());
        let steps: serde_json::Value =
            serde_json::from_str(include_str!("../../tests/fixtures/preparation/node.json")).unwrap();
        assert!(
            validate(
                "any-package",
                &serde_json::json!({"post_install_steps":steps})
            )
            .is_ok()
        );
        let steps: serde_json::Value =
            serde_json::from_str(include_str!("../../tests/fixtures/preparation/openssl@4.json"))
                .unwrap();
        assert!(
            validate(
                "any-package",
                &serde_json::json!({"post_install_steps":steps})
            )
            .is_ok()
        );
        let steps: serde_json::Value =
            serde_json::from_str(include_str!("../../tests/fixtures/preparation/container.json"))
                .unwrap();
        assert!(
            validate(
                "container",
                &serde_json::json!({"post_install_steps":steps})
            )
            .is_err()
        );
    }
}
