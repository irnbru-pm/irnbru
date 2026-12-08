use super::{Result, fs};
use std::{collections::BTreeSet, io::ErrorKind, os::unix::fs::symlink, path::{Path, PathBuf}};

pub(super) fn retarget(root: &Path, dependencies: &[(&str, PathBuf)]) -> Result<()> {
    for entry in walkdir::WalkDir::new(root).min_depth(1) {
        let entry = entry?;
        if !entry.file_type().is_symlink() { continue; }
        let source = entry.path();
        let path = source.strip_prefix(root)?.to_str().ok_or("invalid Qt link path")?;
        let prefix = "../".repeat(path.split('/').count() + 2);
        let target = fs::read_link(source)?;
        let Some(target) = target.to_str().and_then(|target| target.strip_prefix(&prefix)) else { continue; };
        let (named, member) = match target.strip_prefix("opt/").and_then(|target| target.split_once('/')) {
            Some((name, member)) if member == path && path.starts_with("libexec/") => (Some(name), member),
            None if target == path => (None, path),
            _ => return Err(format!("unrecognized Qt compatibility link {path}").into()),
        };
        let framework = member.strip_prefix("Frameworks/").map(|name| format!("lib/{name}"));
        let member = framework.as_deref().unwrap_or(member);
        fs::remove_file(source)?;
        let providers = dependencies.iter().filter(|(name, _)| name.starts_with("qt") && named.is_none_or(|named| named == *name))
            .map(|(name, keg)| (*name, keg.as_path())).collect::<Vec<_>>();
        link_member(root, Path::new(path), Path::new(member), &providers)?;
    }
    Ok(())
}

fn link_member(root: &Path, path: &Path, member: &Path, providers: &[(&str, &Path)]) -> Result<()> {
    let mut matches = Vec::new();
    let mut directories = true;
    for (name, keg) in providers {
        match fs::symlink_metadata(keg.join(member)) {
            Ok(info) => {
                matches.push((*name, *keg));
                directories &= info.is_dir();
            }
            Err(error) if error.kind() == ErrorKind::NotFound => (),
            Err(error) => return Err(error.into()),
        }
    }
    let link = root.join(path);
    match matches.as_slice() {
        [] => return Err(format!("missing Qt provider for {}", member.display()).into()),
        [(name, _)] => {
            let mut target = PathBuf::from("../".repeat(path.components().count() + 2));
            target.push("opt");
            target.push(name);
            target.push(member);
            symlink(target, link)?;
        }
        _ if directories && path == member => {
            // Homebrew merges these directories in its shared prefix.
            let mut children = BTreeSet::new();
            for (_, keg) in &matches {
                for child in fs::read_dir(keg.join(member))? {
                    children.insert(child?.file_name());
                }
            }
            fs::create_dir(link)?;
            for child in children {
                link_member(root, &path.join(&child), &member.join(child), &matches)?;
            }
        }
        _ => return Err(format!("multiple Qt providers for {}", member.display()).into()),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retargets_qt_frameworks_to_the_declared_module() {
        let work = tempfile::tempdir().unwrap();
        let qt = work.path().join("qt");
        let qtbase = work.path().join("qtbase");
        fs::create_dir_all(qt.join("Frameworks")).unwrap();
        fs::create_dir_all(qtbase.join("lib/QtCore.framework")).unwrap();
        let link = qt.join("Frameworks/QtCore.framework");
        symlink("../../../../Frameworks/QtCore.framework", &link).unwrap();
        retarget(&qt, &[("qtbase", qtbase)]).unwrap();
        assert_eq!(fs::read_link(link).unwrap(), Path::new("../../../../opt/qtbase/lib/QtCore.framework"));
    }

    #[test]
    fn merges_qt_shared_directories_without_copying_members() {
        let work = tempfile::tempdir().unwrap();
        let qt = work.path().join("qt");
        let base = work.path().join("qtbase");
        let svg = work.path().join("qtsvg");
        fs::create_dir_all(qt.join("share")).unwrap();
        symlink("../../../../share/qt", qt.join("share/qt")).unwrap();
        for (root, plugin) in [(&base, "base"), (&svg, "svg")] {
            fs::create_dir_all(root.join("share/qt/plugins")).unwrap();
            fs::write(root.join("share/qt/plugins").join(plugin), []).unwrap();
        }
        retarget(&qt, &[("qtbase", base), ("qtsvg", svg)]).unwrap();
        assert_eq!(
            fs::read_link(qt.join("share/qt/plugins/svg")).unwrap(),
            Path::new("../../../../../../opt/qtsvg/share/qt/plugins/svg")
        );
    }
}
