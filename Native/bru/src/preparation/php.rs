use crate::{PREFIX, Result};
use regex::Regex;
use serde_json::{Value, json};
use std::{fs, io::ErrorKind, path::Path};

pub(super) fn prepare_composer(root: &Path, build_prefix: &str) -> Result<()> {
    let path = root.join("bin/composer");
    regular(&path)?;
    Ok(zb_io::extraction::patch::relocate_bottled_phar(
        &path,
        build_prefix,
        PREFIX,
    )?)
}

pub(super) fn reviewed(name: &str, metadata: &Value) -> bool {
    (name == "php"
        || name
            .strip_prefix("php@")
            .and_then(|v| v.split_once('.'))
            .is_some_and(|(major, minor)| {
                [major, minor]
                    .iter()
                    .all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit()))
            }))
        && metadata["post_install_steps"] == json!([{"type": "configure_php"}])
}

pub(super) fn configure(root: &Path, name: &str, version: &str, build_prefix: &str) -> Result<()> {
    let mut parts = version.split('.');
    let (Some(major), Some(minor)) = (parts.next(), parts.next()) else {
        return Err("missing PHP major.minor version".into());
    };
    if [major, minor]
        .iter()
        .any(|part| part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()))
    {
        return Err("invalid PHP major.minor version".into());
    }
    let family = format!("{major}.{minor}");
    if name != "php" && name.strip_prefix("php@") != Some(&family) {
        return Err("PHP version differs from the formula name".into());
    }
    let config = root.join("etc/php").join(&family);
    let lib = root.join("lib/php");
    let pear_relative = format!("share/{name}/pear");
    let pear = root.join(&pear_relative);
    for dir in [&config, &lib, &pear] {
        directory(dir)?;
    }
    let php_config = read(&root.join("bin/php-config"))?;
    let abi = Regex::new(
        r#"(?m)^extension_dir=(["'])([^"'
]*)/pecl/([0-9]+)(["'])$"#,
    )?
    .captures(&php_config)
    .filter(|fields| fields[1] == fields[4])
    .ok_or("unrecognized PHP extension directory")?[3]
        .to_owned();
    let opt = format!("{PREFIX}/opt/{name}");
    let extension_dir = format!("{opt}/lib/php/{abi}");
    let conf_d = config.join("conf.d");
    for dir in [&conf_d, &lib.join(&abi)] {
        match fs::create_dir(dir) {
            Ok(()) => (),
            Err(error) if error.kind() == ErrorKind::AlreadyExists => directory(dir)?,
            Err(error) => return Err(error.into()),
        }
    }
    let pecl = root.join("pecl");
    if fs::read_link(&pecl).ok().as_deref() != Some(Path::new("lib/php")) {
        std::os::unix::fs::symlink("lib/php", pecl)?;
    }
    let directive = Regex::new(r"(?m)^extension_dir\s*=[^\r\n]*$")?;
    for name in ["php.ini", "php.ini-production"] {
        let path = config.join(name);
        let bytes = read(&path)?;
        if directive.find_iter(&bytes).count() != 1 {
            return Err(format!("unrecognized PHP extension_dir in {name}").into());
        }
        let setting = format!("extension_dir = \"{extension_dir}\"");
        fs::write(
            path,
            directive
                .replace(&bytes, regex::NoExpand(&setting))
                .as_bytes(),
        )?;
    }

    let opcache = lib.join(&abi).join("opcache.so");
    if fs::symlink_metadata(&opcache).is_ok() {
        regular(&opcache)?;
        let path = conf_d.join("ext-opcache.ini");
        let setting = format!("zend_extension=\"{extension_dir}/opcache.so\"");
        let bytes = match fs::symlink_metadata(&path) {
            Ok(_) => {
                let before = read(&path)?;
                let directive = Regex::new(r"(?m)^\s*zend_extension\s*=[^\r\n]*$")?;
                if directive.is_match(&before) {
                    directive
                        .replace_all(&before, regex::NoExpand(&setting))
                        .into_owned()
                } else {
                    format!("{}\n{setting}\n", before.trim_end())
                }
            }
            Err(error) if error.kind() == ErrorKind::NotFound => format!("[opcache]\n{setting}\n"),
            Err(error) => return Err(error.into()),
        };
        fs::write(path, bytes)?;
    }

    let pear_home = format!("{opt}/{pear_relative}");
    let config_file = config.join("pear.conf");
    match fs::symlink_metadata(&config_file) {
        Ok(_) => regular(&config_file)?,
        Err(error) if error.kind() == ErrorKind::NotFound => (),
        Err(error) => return Err(error.into()),
    }
    let settings = [
        ("php_ini", format!("/etc/php/{family}/php.ini")),
        ("php_dir", pear_home.clone()),
        ("doc_dir", format!("{pear_home}/doc")),
        ("ext_dir", extension_dir),
        ("bin_dir", format!("{opt}/bin")),
        ("data_dir", format!("{pear_home}/data")),
        ("cfg_dir", format!("{pear_home}/cfg")),
        ("www_dir", format!("{pear_home}/htdocs")),
        ("man_dir", format!("{PREFIX}/share/man")),
        ("test_dir", format!("{pear_home}/test")),
        ("php_bin", format!("{opt}/bin/php")),
    ];
    let mut config = format!("#PEAR_Config 0.9\na:{}:{{", settings.len());
    for (key, value) in settings {
        config.push_str(&serialized_string(key));
        config.push_str(&serialized_string(&value));
    }
    config.push('}');
    fs::write(config_file, config)?;

    let registry = pear.join(".registry");
    directory(&registry)?;
    for entry in fs::read_dir(registry)? {
        let path = entry?.path();
        if path.extension() == Some("reg".as_ref()) {
            let data = read(&path)?;
            fs::write(path, relocate_registry(&data, build_prefix)?)?;
        }
    }
    Ok(())
}

fn directory(path: &Path) -> Result<()> {
    if path.canonicalize()? != path || !fs::symlink_metadata(path)?.is_dir() {
        return Err("redirected PHP directory".into());
    }
    Ok(())
}

fn regular(path: &Path) -> Result<()> {
    if path.canonicalize()? != path || !fs::symlink_metadata(path)?.is_file() {
        return Err("redirected PHP configuration input".into());
    }
    Ok(())
}

fn read(path: &Path) -> Result<String> {
    regular(path)?;
    if path.metadata()?.len() > 1024 * 1024 {
        return Err("PHP configuration input is too large".into());
    }
    Ok(fs::read_to_string(path)?)
}

fn serialized_string(value: &str) -> String {
    format!("s:{}:\"{value}\";", value.len())
}

fn relocate_registry(input: &str, build_prefix: &str) -> Result<String> {
    let cellar = format!("{build_prefix}/Cellar");
    let store = format!("{PREFIX}/pkg");
    // Homebrew inserts placeholders without updating PHP's serialized byte counts.
    let input = input
        .replace("@@HOMEBREW_CELLAR@@", &cellar)
        .replace("@@HOMEBREW_PREFIX@@", build_prefix);
    // Rewrite system paths before counting bytes, since the generic pass cannot
    // adjust the length fields in serialized PHP strings.
    let system = Regex::new(&format!(r"{PREFIX}/(etc|var)(/|$)"))?;
    let strings = Regex::new(r#"s:([0-9]+):"#)?;
    let mut output = String::with_capacity(input.len());
    let mut offset = 0;
    while let Some(found) = strings.captures_at(&input, offset) {
        let header = found.get(0).unwrap();
        let start = header.end() + 1;
        let end = start
            .checked_add(found[1].parse()?)
            .ok_or("invalid PEAR registry string length")?;
        let value = input
            .get(start..end)
            .filter(|_| {
                input.as_bytes().get(header.end()) == Some(&b'"')
                    && input.as_bytes().get(end..end + 2) == Some(b"\";")
            })
            .ok_or("invalid PEAR registry string")?;
        output.push_str(&input[offset..header.start()]);
        let value = value.replace(&cellar, &store).replace(build_prefix, PREFIX);
        output.push_str(&serialized_string(&system.replace_all(&value, "/$1$2")));
        offset = end + 2;
    }
    output.push_str(&input[offset..]);
    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn php_recipe_matches_only_core_php_and_the_reviewed_step() {
        let metadata = json!({"post_install_steps": [{"type": "configure_php"}]});
        assert!(reviewed("php", &metadata));
        assert!(reviewed("php@8.4", &metadata));
        assert!(!reviewed("composer", &metadata));
        let changed = json!({"post_install_steps": [{"type": "configure_php", "guards": []}]});
        assert!(!reviewed("php", &changed));
    }

    #[test]
    fn php_stages_ini_defaults_and_only_enables_a_shipped_opcache() {
        let scratch = tempfile::tempdir().unwrap();
        let root = scratch.path().canonicalize().unwrap();
        let config = root.join("etc/php/8.4");
        for dir in [
            &config,
            &root.join("bin"),
            &root.join("lib/php"),
            &root.join("share/php@8.4/pear/.registry"),
        ] {
            fs::create_dir_all(dir).unwrap();
        }
        fs::write(
            root.join("bin/php-config"),
            "extension_dir='/bottle/pecl/20240924'\n",
        )
        .unwrap();
        for name in ["php.ini", "php.ini-production"] {
            fs::write(
                config.join(name),
                "extension_dir = \"/old\"\nmemory_limit = 128M\n",
            )
            .unwrap();
        }
        configure(&root, "php@8.4", "8.4.2", "/opt/homebrew").unwrap();
        assert_eq!(
            fs::read_to_string(config.join("php.ini")).unwrap(),
            "extension_dir = \"/opt/bru/opt/php@8.4/lib/php/20240924\"\nmemory_limit = 128M\n"
        );
        assert!(config.join("conf.d").is_dir());
        assert!(
            fs::read_to_string(config.join("pear.conf"))
                .unwrap()
                .contains(&serialized_string(
                    "/opt/bru/opt/php@8.4/share/php@8.4/pear",
                ))
        );
        assert!(fs::read_to_string(config.join("pear.conf"))
            .unwrap()
            .contains(&serialized_string("/etc/php/8.4/php.ini")));
        let opcache_ini = config.join("conf.d/ext-opcache.ini");
        assert!(!opcache_ini.exists());
        assert_eq!(
            fs::read_link(root.join("pecl")).unwrap(),
            Path::new("lib/php")
        );

        fs::write(root.join("lib/php/20240924/opcache.so"), "module").unwrap();
        fs::write(
            &opcache_ini,
            "zend_extension=/old/opcache.so\nopcache.enable=1\n",
        )
        .unwrap();
        configure(&root, "php@8.4", "8.4.2", "/opt/homebrew").unwrap();
        assert_eq!(
            fs::read_to_string(opcache_ini).unwrap(),
            "zend_extension=\"/opt/bru/opt/php@8.4/lib/php/20240924/opcache.so\"\nopcache.enable=1\n"
        );
    }

    #[test]
    fn pear_registry_relocates_paths_and_updates_serialized_byte_counts() {
        let original = "/opt/homebrew/Cellar/php/8.6.0/share/php/pear";
        let input = format!(
            "a:1:{{{}}}",
            serialized_string(&format!("{original}/é;\".php"))
        )
        .replace("/opt/homebrew/Cellar", "@@HOMEBREW_CELLAR@@");
        let expected = format!(
            "a:1:{{{}}}",
            serialized_string("/opt/bru/pkg/php/8.6.0/share/php/pear/é;\".php")
        );
        assert_eq!(
            relocate_registry(&input, "/opt/homebrew").unwrap(),
            expected
        );
        let ini = serialized_string("/opt/homebrew/etc/php.ini");
        assert_eq!(relocate_registry(&ini, "/opt/homebrew").unwrap(), serialized_string("/etc/php.ini"));
        assert!(relocate_registry("s:99:\"bad\";", "/opt/homebrew").is_err());
    }
}
