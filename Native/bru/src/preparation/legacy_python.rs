use crate::{PREFIX, Result};
use serde_json::{Value, json};
use std::{
    fs::{self, File},
    io::{Read, Write},
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
};

pub(super) fn reviewed<'a>(name: &'a str, metadata: &Value) -> Option<&'a str> {
    let version = name.strip_prefix("python@")?;
    (matches!(version, "3.10" | "3.11")
        && metadata["post_install_steps"] == json!([{"type": "bootstrap_cpython"}]))
    .then_some(version)
}

pub(super) fn bootstrap(root: &Path, name: &str, version: &str) -> Result<()> {
    let stdlib = root.join(format!(
        "Frameworks/Python.framework/Versions/{version}/lib/python{version}"
    ));
    let bundled = stdlib.join("ensurepip/_bundled");
    let libexec = root.join("libexec");
    let bin = root.join("bin");
    let aliases = libexec.join("bin");
    for dir in [&stdlib, &bundled, &libexec, &bin, &aliases] {
        if dir.canonicalize()? != *dir || !fs::symlink_metadata(dir)?.is_dir() {
            return Err("redirected Python bootstrap directory".into());
        }
    }

    let site_packages = stdlib.join("site-packages");
    fs::create_dir(&site_packages)?;
    for (dir, package) in [
        (&bundled, "pip"),
        (&bundled, "setuptools"),
        (&libexec, "wheel"),
    ] {
        install_wheel(&bundled_wheel(dir, package)?, &site_packages)?;
    }

    // Homebrew redirects the framework's package directory to shared mutable state.
    // Keep the rest of its startup behavior, including the stable interpreter path for venvs.
    let sitecustomize = stdlib.join("sitecustomize.py");
    if sitecustomize.canonicalize()? != sitecustomize
        || !fs::symlink_metadata(&sitecustomize)?.is_file()
    {
        return Err("redirected Python sitecustomize".into());
    }
    let original = fs::read_to_string(&sitecustomize)?;
    let (before, rest) = original
        .split_once("    # the Cellar site-packages is a symlink to the HOMEBREW_PREFIX\n")
        .ok_or("unrecognized bottled Python sitecustomize")?;
    let (_, after) = rest
        .split_once("    # Set the sys.executable to use the opt_prefix.")
        .ok_or("unrecognized bottled Python sitecustomize")?;
    fs::write(
        sitecustomize,
        format!("{before}    # Set the sys.executable to use the opt_prefix.{after}"),
    )?;

    for (command, module) in [
        ("pip", "pip._internal.cli.main"),
        ("wheel", "wheel._commands"),
    ] {
        let executable = format!("{command}{version}");
        let script = format!(
            "#!{PREFIX}/opt/{name}/bin/python{version}\nfrom {module} import main\nraise SystemExit(main())\n"
        );
        let path = bin.join(&executable);
        let mut launcher = File::create_new(&path)?;
        launcher.write_all(script.as_bytes())?;
        launcher.set_permissions(fs::Permissions::from_mode(0o755))?;
        for alias in [command.to_owned(), format!("{command}3")] {
            symlink(format!("../../bin/{executable}"), aliases.join(alias))?;
        }
    }
    Ok(())
}

fn bundled_wheel(dir: &Path, package: &str) -> Result<PathBuf> {
    let prefix = format!("{package}-");
    let mut matches = Vec::new();
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        if entry
            .file_name()
            .to_str()
            .is_some_and(|name| name.starts_with(&prefix) && name.ends_with("-py3-none-any.whl"))
        {
            if !entry.file_type()?.is_file() {
                return Err("redirected Python bootstrap wheel".into());
            }
            matches.push(entry.path());
        }
    }
    let [wheel] = matches.as_slice() else {
        return Err(format!("expected one bottled {package} wheel").into());
    };
    Ok(wheel.clone())
}

fn install_wheel(path: &Path, destination: &Path) -> Result<()> {
    const MAX_WHEEL_BYTES: u64 = 32 * 1024 * 1024;
    let mut archive = zip::ZipArchive::new(File::open(path)?)?;
    if archive.len() > 4096 {
        return Err("too many Python bootstrap wheel members".into());
    }
    let mut remaining = MAX_WHEEL_BYTES;
    for i in 0..archive.len() {
        let mut member = archive.by_index(i)?;
        let name = member.name()?.into_owned();
        let relative = name.strip_suffix('/').unwrap_or(&name);
        if !super::safe_path(relative) || relative.split('/').any(|part| part.ends_with(".data")) {
            return Err("unsupported Python bootstrap wheel path".into());
        }
        let file_type = member.unix_mode().map(|mode| mode & 0o170000);
        let target = destination.join(relative);
        if member.is_dir() && matches!(file_type, None | Some(0o040000)) && member.size() == 0 {
            fs::create_dir_all(target)?;
        } else if !member.is_dir() && matches!(file_type, None | Some(0o100000)) {
            let size = member.size();
            remaining = remaining
                .checked_sub(size)
                .ok_or("expanded Python wheel is too large")?;
            fs::create_dir_all(target.parent().unwrap())?;
            if std::io::copy(
                &mut member.by_ref().take(size + 1),
                &mut File::create_new(target)?,
            )? != size
            {
                return Err("invalid Python wheel member size".into());
            }
        } else {
            return Err("unsupported Python bootstrap wheel member".into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bootstraps_only_bottled_wheels_and_keeps_site_packages_in_the_keg() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let stdlib = root.join("Frameworks/Python.framework/Versions/3.11/lib/python3.11");
        let bundled = stdlib.join("ensurepip/_bundled");
        let libexec = root.join("libexec");
        for dir in [&bundled, &libexec.join("bin"), &root.join("bin")] {
            fs::create_dir_all(dir).unwrap();
        }
        for (dir, name) in [
            (&bundled, "pip"),
            (&bundled, "setuptools"),
            (&libexec, "wheel"),
        ] {
            let file = File::create(dir.join(format!("{name}-1.0-py3-none-any.whl"))).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            zip.start_file(
                format!("{name}/__init__.py"),
                zip::write::SimpleFileOptions::default(),
            )
            .unwrap();
            zip.write_all(b"pass\n").unwrap();
            zip.finish().unwrap();
        }
        let custom = stdlib.join("sitecustomize.py");
        fs::write(&custom, "    # the Cellar site-packages is a symlink to the HOMEBREW_PREFIX\n    redirect\n    # Set the sys.executable to use the opt_prefix.\n    stable\n").unwrap();
        bootstrap(&root, "python@3.11", "3.11").unwrap();
        for name in ["pip", "setuptools", "wheel"] {
            assert_eq!(
                fs::read(stdlib.join(format!("site-packages/{name}/__init__.py"))).unwrap(),
                b"pass\n"
            );
        }
        assert!(
            fs::read_to_string(custom)
                .unwrap()
                .ends_with("    stable\n")
        );
        assert_eq!(
            fs::read_link(libexec.join("bin/pip")).unwrap(),
            Path::new("../../bin/pip3.11")
        );
    }

    #[test]
    fn refuses_wheel_members_that_escape_the_site_packages_directory() {
        let tmp = tempfile::tempdir().unwrap();
        let archive = tmp.path().join("test.whl");
        let mut zip = zip::ZipWriter::new(File::create(&archive).unwrap());
        zip.start_file("../escape", zip::write::SimpleFileOptions::default())
            .unwrap();
        zip.write_all(b"escape").unwrap();
        zip.finish().unwrap();
        let destination = tmp.path().join("site-packages");
        fs::create_dir(&destination).unwrap();
        assert!(install_wheel(&archive, &destination).is_err());
        assert!(!tmp.path().join("escape").exists());
    }
}
