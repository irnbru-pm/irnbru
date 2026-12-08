use crate::Result;
use std::{fs, io::ErrorKind, os::unix::fs::symlink, path::Path};
use zb_core::{PostInstallStep, StepAction};

const CLANG_CONFIG_TARGET: &str = "../../../../etc/clang";

pub(super) fn detach_clang_config_link(root: &Path, recipe: &[PostInstallStep]) -> Result<bool> {
    if !recipe
        .iter()
        .any(|step| matches!(step.action, StepAction::ConfigureClangSystem))
    {
        return Ok(false);
    }
    let etc = root.join("etc");
    match fs::symlink_metadata(&etc) {
        Ok(info) if info.is_dir() => (),
        Ok(_) => return Err("redirected Clang configuration directory".into()),
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error.into()),
    }
    let link = etc.join("clang");
    match fs::symlink_metadata(&link) {
        Ok(info) if info.is_dir() => return Ok(false),
        Ok(info)
            if info.is_symlink() && fs::read_link(&link)? == Path::new(CLANG_CONFIG_TARGET) =>
        {
            ()
        }
        Ok(_) => return Err("unrecognized Clang configuration link".into()),
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error.into()),
    }
    fs::remove_file(link)?;
    Ok(true)
}

pub(super) fn restore_clang_config_link(root: &Path) -> Result<()> {
    // Keep defaults in the receipt and preserve Clang's lookup of the shared configuration.
    let etc = root.join("etc");
    let defaults = root.join("etc.example");
    if fs::symlink_metadata(&defaults).is_ok() {
        return Err("conflicting Clang configuration defaults".into());
    }
    fs::rename(&etc, defaults)?;
    fs::create_dir(&etc)?;
    symlink(CLANG_CONFIG_TARGET, etc.join("clang"))?;
    Ok(())
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use crate::preparation::{hooks, stage_defaults};

    #[test]
    fn stages_clang_defaults_without_following_the_runtime_link() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let default = root.join(".bottle/etc/clang/unversioned.cfg");
        fs::create_dir_all(default.parent().unwrap()).unwrap();
        fs::write(default, "shipped default").unwrap();
        fs::create_dir(root.join("etc")).unwrap();
        let link = root.join("etc/clang");
        symlink(CLANG_CONFIG_TARGET, &link).unwrap();
        let recipe: [PostInstallStep; 1] =
            serde_json::from_value(serde_json::json!([{"type": "configure_clang_system"}]))
                .unwrap();

        assert!(detach_clang_config_link(&root, &recipe).unwrap());
        stage_defaults(&root).unwrap();
        hooks::prepare_files("llvm@22", "22.1.8", &root, &recipe).unwrap();
        restore_clang_config_link(&root).unwrap();
        let defaults = root.join("etc.example/clang");
        assert_eq!(
            fs::read_link(&link).unwrap(),
            Path::new(CLANG_CONFIG_TARGET)
        );
        assert_eq!(
            fs::read_to_string(defaults.join("unversioned.cfg")).unwrap(),
            "shipped default"
        );
        assert_eq!(fs::read_dir(defaults).unwrap().count(), 7);

        fs::remove_file(&link).unwrap();
        symlink("/etc/clang", &link).unwrap();
        assert!(detach_clang_config_link(&root, &recipe).is_err());
        assert_eq!(fs::read_link(link).unwrap(), Path::new("/etc/clang"));
    }
}
