//! Declarative file preparation confined to one unpublished keg. Never executes commands.
use super::{PostInstallContext, StepError, StepFailure, guard_holds, paths, steps, template};
use std::{
    collections::{HashMap, HashSet},
    fs,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::{Component, Path, PathBuf},
};
use zb_core::{Guard, PathBase, PathSpec, PostInstallStep, StepAction, Sudo};

fn unsupported() -> StepError {
    StepError::Unsupported(
        "requires execution or paths outside the unpublished keg; no host changes were made".into(),
    )
}

// Resolve only formula-owned paths. etc/var are supplied examples, not live host state.
fn path(ctx: &PostInstallContext, spec: &mut PathSpec) -> Result<(), StepError> {
    normalize_path(ctx, spec, false)
}

fn normalize_path(
    ctx: &PostInstallContext,
    spec: &mut PathSpec,
    glob: bool,
) -> Result<(), StepError> {
    if spec.formula.is_some() {
        return Err(unsupported());
    }
    let base = match spec.base {
        PathBase::Prefix => ctx.keg.clone(),
        PathBase::Bin => ctx.keg.join("bin"),
        PathBase::Sbin => ctx.keg.join("sbin"),
        PathBase::Lib => ctx.keg.join("lib"),
        PathBase::Libexec => ctx.keg.join("libexec"),
        PathBase::Share => ctx.keg.join("share"),
        PathBase::Pkgshare => ctx.keg.join("share").join(&ctx.name),
        PathBase::Etc => ctx.keg.join("etc"),
        PathBase::Var => ctx.keg.join("var"),
        PathBase::Pkgetc => ctx.keg.join("etc").join(&ctx.name),
        PathBase::Frameworks => ctx.keg.join("Frameworks"),
        PathBase::BashCompletion => ctx.keg.join("etc/bash_completion.d"),
        PathBase::ZshCompletion => ctx.keg.join("share/zsh/site-functions"),
        PathBase::FishCompletion => ctx.keg.join("share/fish/vendor_completions.d"),
        PathBase::PwshCompletion => ctx.keg.join("share/pwsh/completions"),
        PathBase::Absolute => PathBuf::new(),
        _ => return Err(unsupported()),
    };
    let expanded = template::expand(ctx, &spec.path)?;
    if expanded.contains('\0')
        || (!glob && expanded.contains(['*', '?', '[', '{']))
        || expanded.contains("{{")
    {
        return Err(unsupported());
    }
    let resolved = base.join(expanded);
    if !resolved.starts_with(&ctx.keg)
        || resolved == ctx.keg
        || resolved
            .components()
            .any(|c| matches!(c, Component::ParentDir | Component::CurDir))
    {
        return Err(unsupported());
    }
    spec.base = PathBase::Absolute;
    spec.path = resolved.to_string_lossy().into();
    Ok(())
}

fn normalize(
    ctx: &PostInstallContext,
    step: &PostInstallStep,
) -> Result<PostInstallStep, StepError> {
    let mut step = step.clone();
    for guard in &mut step.guards {
        match guard {
            Guard::IfExists(p) | Guard::UnlessExists(p) => path(ctx, p)?,
            Guard::On(_) => {}
        }
    }
    match &mut step.action {
        StepAction::Mkdir { path: p }
        | StepAction::MkdirP { path: p }
        | StepAction::Touch { path: p }
        | StepAction::Write { path: p, .. }
        | StepAction::Inreplace { path: p, .. } => path(ctx, p)?,
        StepAction::Copy {
            source,
            target,
            source_glob: false,
            ..
        }
        | StepAction::Move {
            source,
            target,
            source_glob: false,
            ..
        }
        | StepAction::MoveChildren { source, target } => {
            path(ctx, source)?;
            path(ctx, target)?;
        }
        StepAction::InstallGzippedExecutable { source, target } => {
            path(ctx, source)?;
            path(ctx, target)?;
            if Path::new(&source.path) == Path::new(&target.path) {
                return Err(unsupported());
            }
        }
        StepAction::Remove {
            paths,
            sudo: Sudo::Never,
            ..
        } => {
            for p in paths {
                path(ctx, p)?;
            }
        }
        StepAction::Symlink {
            source,
            target,
            source_glob,
            sudo: Sudo::Never,
            ..
        } => {
            normalize_path(ctx, source, *source_glob)?;
            path(ctx, target)?;
        }
        StepAction::SetPermissions {
            paths, permissions, ..
        } if matches!(permissions.as_str(), "u+w" | "0755") => {
            for p in paths {
                normalize_path(ctx, p, true)?;
            }
        }
        // GCC's macOS runtimes are already bottled. Clang needs only the native SDK writer.
        StepAction::ConfigureGccRuntime | StepAction::ConfigureClangSystem if cfg!(target_os = "macos") => {}
        StepAction::Warn { .. } => {}
        _ => return Err(unsupported()),
    }
    Ok(step)
}

/// Preflight the whole recipe before any changes. The caller supplies a private keg context.
pub fn validate_isolated_steps(
    ctx: &PostInstallContext,
    input: &[PostInstallStep],
) -> Result<(), StepFailure> {
    if input.len() > 256 {
        return Err(StepFailure {
            index: 0,
            kind: "budget".into(),
            error: unsupported(),
        });
    }
    for (index, step) in input.iter().enumerate() {
        normalize(ctx, step).map_err(|error| StepFailure {
            index,
            kind: step.action.kind().into(),
            error,
        })?;
    }
    Ok(())
}

// Reject redirected operands, including nested links in recursive copy/move operations.
// Existing unrelated keg symlinks are untouched. The isolated worker has exclusive access.
fn check_path(root: &Path, value: &Path) -> Result<(), StepError> {
    let relative = value.strip_prefix(root).map_err(|_| unsupported())?;
    let mut p = root.to_path_buf();
    for component in relative.components() {
        p.push(component);
        match fs::symlink_metadata(&p) {
            Ok(m) if m.is_symlink() => return Err(unsupported()),
            Ok(_) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => break,
            Err(e) => return Err(StepError::io("inspecting preparation path")(e)),
        }
    }
    Ok(())
}

fn check(root: &Path, value: &Path) -> Result<(), StepError> {
    check_path(root, value)?;
    if value.is_dir() {
        for e in walkdir::WalkDir::new(value).follow_links(false) {
            let e = e.map_err(|e| StepError::Failed(e.to_string()))?;
            if e.file_type().is_symlink() {
                return Err(unsupported());
            }
        }
    }
    Ok(())
}

pub fn run_isolated_steps(
    ctx: &PostInstallContext,
    input: &[PostInstallStep],
) -> Result<Vec<String>, StepFailure> {
    run_isolated_steps_tracking_modes(ctx, input, &mut HashSet::new())
}

/// Record files whose owner-write bit must survive sealing, even when the bit
/// was already set in staging. File identities survive keg-local renames.
pub fn run_isolated_steps_tracking_modes(
    ctx: &PostInstallContext,
    input: &[PostInstallStep],
    writable: &mut HashSet<(u64, u64)>,
) -> Result<Vec<String>, StepFailure> {
    validate_isolated_steps(ctx, input)?;
    let mut guards = HashMap::new();
    let mut notices = Vec::new();
    for (index, original) in input.iter().enumerate() {
        let fail = |error| StepFailure {
            index,
            kind: original.action.kind().into(),
            error,
        };
        let step = normalize(ctx, original).map_err(fail)?;
        let mut applies = true;
        for guard in &step.guards {
            if let Guard::IfExists(p) | Guard::UnlessExists(p) = guard {
                check(&ctx.keg, Path::new(&p.path)).map_err(fail)?;
            }
            let holds = if let Some(v) = guards.get(guard) {
                *v
            } else {
                let v = guard_holds(ctx, guard).map_err(fail)?;
                guards.insert(guard.clone(), v);
                v
            };
            applies &= holds;
        }
        if !applies {
            continue;
        }
        if matches!(step.action, StepAction::ConfigureClangSystem) {
            let config = ctx.keg.join("etc/clang");
            check(&ctx.keg, &config).map_err(fail)?;
            super::clang::configure_clang_system(&config).map_err(fail)?;
            continue;
        }
        if let StepAction::SetPermissions {
            paths,
            permissions,
            non_recursive,
        } = &step.action
        {
            for spec in paths {
                let ancestor = Path::new(&spec.path)
                    .components()
                    .take_while(|c| {
                        !c.as_os_str()
                            .to_string_lossy()
                            .contains(['*', '?', '[', '{'])
                    })
                    .collect::<PathBuf>();
                check_path(&ctx.keg, &ancestor).map_err(fail)?;
                for matched in paths::expand_glob(ctx, spec).map_err(fail)? {
                    check_path(&ctx.keg, &matched).map_err(fail)?;
                    if !matched.exists() {
                        continue;
                    }
                    let mut walk = walkdir::WalkDir::new(matched).follow_links(false);
                    if *non_recursive {
                        walk = walk.max_depth(0);
                    }
                    for entry in walk {
                        let entry = entry.map_err(|e| fail(StepError::Failed(e.to_string())))?;
                        let info = fs::symlink_metadata(entry.path())
                            .map_err(|e| fail(StepError::io("checking mode target")(e)))?;
                        if info.is_file() && info.nlink() == 1 {
                            writable.insert((info.dev(), info.ino()));
                        } else if !info.is_dir() {
                            return Err(fail(unsupported()));
                        }
                        let mode = if permissions == "0755" { 0o755 } else { info.mode() | 0o200 };
                        fs::set_permissions(entry.path(), fs::Permissions::from_mode(mode))
                            .map_err(|e| fail(StepError::io("setting file permissions")(e)))?;
                    }
                }
            }
            continue;
        }
        if let StepAction::Symlink {
            source,
            target,
            force,
            source_glob,
            ..
        } = &step.action
        {
            link(ctx, source, target, *force, *source_glob).map_err(fail)?;
            continue;
        }
        let mut operands = Vec::new();
        match &step.action {
            StepAction::Mkdir { path }
            | StepAction::MkdirP { path }
            | StepAction::Touch { path }
            | StepAction::Write { path, .. }
            | StepAction::Inreplace { path, .. } => operands.push(path),
            StepAction::Copy { source, target, .. }
            | StepAction::Move { source, target, .. }
            | StepAction::MoveChildren { source, target }
            | StepAction::InstallGzippedExecutable { source, target } => {
                operands.push(source);
                operands.push(target);
            }
            StepAction::Remove { paths, .. } => operands.extend(paths),
            StepAction::ConfigureGccRuntime | StepAction::Warn { .. } => {}
            _ => return Err(fail(unsupported())),
        }
        for p in operands {
            if let StepAction::Copy {
                source,
                recursive: true,
                ..
            } = &step.action
            {
                if p == source {
                    check_path(&ctx.keg, Path::new(&p.path)).map_err(fail)?;
                    let tree = Path::new(&p.path);
                    for entry in walkdir::WalkDir::new(tree).follow_links(false) {
                        let entry = entry.map_err(|e| fail(StepError::Failed(e.to_string())))?;
                        if entry.file_type().is_symlink() {
                            let target = fs::read_link(entry.path())
                                .map_err(|e| fail(StepError::io("reading copied link")(e)))?;
                            let resolved = entry
                                .path()
                                .canonicalize()
                                .map_err(|e| fail(StepError::io("resolving copied link")(e)))?;
                            if target.is_absolute() || !resolved.starts_with(tree) {
                                return Err(fail(unsupported()));
                            }
                        }
                    }
                    continue;
                }
            }
            check(&ctx.keg, Path::new(&p.path)).map_err(fail)?;
        }
        if let Some(notice) = steps::run_step(ctx, &step.action).map_err(fail)? {
            notices.push(notice);
        }
    }
    Ok(notices)
}

/// Non-glob link inputs can be supplied by a dependency's immutable configuration examples.
pub fn isolated_link_sources(
    ctx: &PostInstallContext,
    input: &[PostInstallStep],
) -> Result<Vec<PathBuf>, StepError> {
    input
        .iter()
        .filter_map(|step| match normalize(ctx, step) {
            Ok(PostInstallStep {
                action:
                    StepAction::Symlink {
                        source,
                        source_glob: false,
                        ..
                    },
                ..
            }) => Some(Ok(PathBuf::from(source.path))),
            Ok(_) => None,
            Err(e) => Some(Err(e)),
        })
        .collect()
}

fn link(
    ctx: &PostInstallContext,
    source: &PathSpec,
    target: &PathSpec,
    force: bool,
    glob: bool,
) -> Result<(), StepError> {
    // Check the literal ancestor before glob expansion; never walk a redirected root.
    let source_path = Path::new(&source.path);
    let mut ancestor = PathBuf::new();
    for component in source_path.components() {
        if component
            .as_os_str()
            .to_string_lossy()
            .contains(['*', '?', '[', '{'])
        {
            break;
        }
        ancestor.push(component);
    }
    check_path(&ctx.keg, &ancestor)?;
    let sources = if glob {
        paths::expand_glob(ctx, source)?
    } else {
        vec![source_path.to_path_buf()]
    };
    if sources.len() > 32000 {
        return Err(unsupported());
    }
    let target = Path::new(&target.path);
    check_path(&ctx.keg, target.parent().ok_or_else(unsupported)?)?;
    if target.is_symlink() && (glob || !force) {
        return Err(unsupported());
    }
    let directory = glob && (sources.len() > 1 || target.is_dir());
    if directory {
        fs::create_dir_all(target).map_err(StepError::io("creating link directory"))?;
    }
    for source in sources {
        check(&ctx.keg, &source)?;
        let destination = if directory {
            target.join(source.file_name().ok_or_else(unsupported)?)
        } else {
            target.to_path_buf()
        };
        let parent = destination.parent().ok_or_else(unsupported)?;
        check_path(&ctx.keg, parent)?;
        fs::create_dir_all(parent).map_err(StepError::io("creating link parent"))?;
        if force && fs::symlink_metadata(&destination).is_ok_and(|m| m.is_file() || m.is_symlink())
        {
            fs::remove_file(&destination).map_err(StepError::io("replacing link"))?;
        }
        // Relative targets survive moving the prepared tree into its final generation.
        let from: Vec<_> = parent.components().collect();
        let to: Vec<_> = source.components().collect();
        let common = from.iter().zip(&to).take_while(|(a, b)| a == b).count();
        let mut relative = PathBuf::new();
        for _ in common..from.len() {
            relative.push("..");
        }
        for part in &to[common..] {
            relative.push(part.as_os_str());
        }
        std::os::unix::fs::symlink(relative, destination)
            .map_err(StepError::io("creating link"))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn context(root: &Path) -> PostInstallContext {
        PostInstallContext {
            prefix: root.into(),
            cellar: root.into(),
            keg: root.into(),
            temp: root.join("tmp"),
            cache: root.join("cache"),
            name: "fixture".into(),
            version: "1".into(),
        }
    }
    fn steps(value: serde_json::Value) -> Vec<PostInstallStep> {
        serde_json::from_value(value).unwrap()
    }
    #[test]
    fn owner_write_tracks_only_matching_files_and_respects_guards() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let dir = root.join("share/templates/nested");
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("activate");
        fs::write(&file, "template").unwrap();
        fs::set_permissions(&file, fs::Permissions::from_mode(0o444)).unwrap();
        fs::write(root.join("share/other"), "untouched").unwrap();
        let ctx = context(&root);
        let recipe = steps(
            serde_json::json!([{"type":"set_permissions","paths":[{"base":"share","path":"templates/**/*"}],"permissions":"u+w","non_recursive":true}]),
        );
        let mut writable = HashSet::new();
        run_isolated_steps_tracking_modes(&ctx, &recipe, &mut writable).unwrap();
        let info = file.metadata().unwrap();
        assert_eq!(info.mode() & 0o777, 0o644);
        assert_eq!(writable, HashSet::from([(info.dev(), info.ino())]));
        let guarded = steps(
            serde_json::json!([{"type":"set_permissions","paths":[{"base":"share","path":"other"}],"permissions":"u+w","guards":[{"condition":"on","value":"linux","id":"1"}]}]),
        );
        #[cfg(target_os = "macos")]
        run_isolated_steps_tracking_modes(&ctx, &guarded, &mut writable).unwrap();
        assert_eq!(writable.len(), 1);
        std::os::unix::fs::symlink(root.join("share/other"), dir.join("link")).unwrap();
        assert!(run_isolated_steps(&ctx, &recipe).is_err());
    }

    #[test]
    fn redis_module_permissions_make_matched_files_executable_and_owner_writable() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let modules = root.join("lib/redis/modules");
        fs::create_dir_all(&modules).unwrap();
        let file = modules.join("rejson.so");
        let other = root.join("lib/redis/other.so");
        for path in [&file, &other] {
            fs::write(path, "fixture").unwrap();
            fs::set_permissions(path, fs::Permissions::from_mode(0o640)).unwrap();
        }
        let ctx = context(&root);
        let mut recipe = serde_json::json!([{
            "type":"set_permissions", "paths":[{"base":"lib", "path":"redis/modules/*"}], "permissions":"0755"
        }]);
        let mut writable = HashSet::new();
        run_isolated_steps_tracking_modes(&ctx, &steps(recipe.clone()), &mut writable).unwrap();
        let info = file.metadata().unwrap();
        assert_eq!(info.mode() & 0o7777, 0o755);
        assert_eq!(writable, HashSet::from([(info.dev(), info.ino())]));
        assert_eq!(other.metadata().unwrap().mode() & 0o7777, 0o640);

        std::os::unix::fs::symlink(&other, modules.join("redirect.so")).unwrap();
        assert!(run_isolated_steps(&ctx, &steps(recipe.clone())).is_err());
        assert_eq!(other.metadata().unwrap().mode() & 0o7777, 0o640);
        recipe[0]["permissions"] = "0777".into();
        assert!(validate_isolated_steps(&ctx, &steps(recipe)).is_err());
    }

    #[test]
    fn bazel_gzip_step_replaces_only_the_staged_executable() {
        use std::io::Write;

        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let dir = root.join("libexec/bin");
        fs::create_dir_all(&dir).unwrap();
        let source = dir.join("bazel-real.gz");
        let target = dir.join("bazel-real");
        let ctx = context(&root);
        let recipe = steps(serde_json::json!([{
            "type":"install_gzipped_executable",
            "source":{"base":"libexec","path":"bin/bazel-real.gz"},
            "target":{"base":"libexec","path":"bin/bazel-real"}
        }]));
        fs::write(&target, b"placeholder").unwrap();
        fs::write(&source, b"invalid gzip").unwrap();
        assert!(run_isolated_steps(&ctx, &recipe).is_err());
        assert_eq!(fs::read(&target).unwrap(), b"placeholder");
        assert!(source.exists());

        let mut gzip = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
        gzip.write_all(b"bundled executable").unwrap();
        fs::write(&source, gzip.finish().unwrap()).unwrap();
        fs::remove_file(&target).unwrap();
        std::os::unix::fs::symlink(&source, &target).unwrap();
        assert!(run_isolated_steps(&ctx, &recipe).is_err());
        fs::remove_file(&target).unwrap();
        run_isolated_steps(&ctx, &recipe).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"bundled executable");
        assert_eq!(target.metadata().unwrap().mode() & 0o7777, 0o755);
        assert!(!source.exists());
        run_isolated_steps(&ctx, &recipe).unwrap();
        assert_eq!(fs::read(&target).unwrap(), b"bundled executable");
    }

    #[test]
    fn gcc_runtime_hook_accepts_bottled_macos_libraries() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let ctx = context(&root);
        let recipe = steps(serde_json::json!([{"type": "configure_gcc_runtime"}]));
        assert_eq!(validate_isolated_steps(&ctx, &recipe).is_ok(), cfg!(target_os = "macos"));
        assert_eq!(run_isolated_steps(&ctx, &recipe).is_ok(), cfg!(target_os = "macos"));
        assert_eq!(fs::read_dir(root).unwrap().count(), 0);
    }

    #[test]
    fn links_and_globs_are_confined_and_survive_moving_the_keg() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        let ctx = context(&root);
        fs::create_dir_all(root.join("share/man/man1")).unwrap();
        fs::create_dir_all(root.join("libexec/man")).unwrap();
        fs::write(root.join("libexec/man/npm.1"), "manual").unwrap();
        fs::write(root.join("libexec/man/npx.1"), "manual").unwrap();
        let recipe = steps(
            serde_json::json!([{"type":"symlink","source":{"base":"libexec","path":"man/{npm,npx}*"},"target":{"base":"share","path":"man/man1"},"source_glob":true,"force":true}]),
        );
        run_isolated_steps(&ctx, &recipe).unwrap();
        assert_eq!(
            fs::read_to_string(root.join("share/man/man1/npm.1")).unwrap(),
            "manual"
        );
        assert!(
            !fs::read_link(root.join("share/man/man1/npm.1"))
                .unwrap()
                .is_absolute()
        );
        run_isolated_steps(&ctx, &recipe).unwrap();
        let outside = tempfile::tempdir().unwrap();
        fs::remove_dir_all(root.join("share/man")).unwrap();
        std::os::unix::fs::symlink(outside.path(), root.join("share/man")).unwrap();
        assert!(run_isolated_steps(&ctx, &recipe).is_err());
        assert_eq!(fs::read_dir(outside.path()).unwrap().count(), 0);
    }
    #[test]
    fn reusable_file_steps_and_cached_guards() {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().canonicalize().unwrap();
        let ctx = context(&root);
        let input = steps(serde_json::json!([
            {"type":"write","path":{"base":"share","path":"source"},"content":"hello"},
            {"type":"mkdir_p","path":{"base":"etc","path":"fixture"}},
            {"type":"copy","source":{"base":"share","path":"source"},"target":{"base":"pkgetc","path":"config"}},
            {"type":"inreplace","path":{"base":"pkgetc","path":"config"},"before":"hello","after":"world"},
            {"type":"move","source":{"base":"share","path":"source"},"target":{"base":"share","path":"moved"}},
            {"type":"remove","paths":[{"base":"share","path":"moved"}]}
        ]));
        run_isolated_steps(&ctx, &input).unwrap();
        assert_eq!(
            fs::read_to_string(root.join("etc/fixture/config")).unwrap(),
            "world"
        );
        assert!(!root.join("share/moved").exists());
    }
    #[test]
    fn unsupported_recipe_is_rejected_before_any_mutation() {
        let temp = tempfile::tempdir().unwrap();
        let ctx = context(temp.path());
        let input = steps(serde_json::json!([
            {"type":"mkdir_p","path":{"base":"prefix","path":"created"}},
            {"type":"run","command":{"path":"/bin/true"}}
        ]));
        assert!(run_isolated_steps(&ctx, &input).is_err());
        assert!(!temp.path().join("created").exists());
    }
    #[test]
    fn paths_and_recursive_operands_cannot_escape() {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().canonicalize().unwrap();
        let ctx = context(&root);
        for p in [
            serde_json::json!({"base":"prefix","path":"../escape"}),
            serde_json::json!({"path":"/etc/config"}),
            serde_json::json!({"base":"home","path":"config"}),
        ] {
            assert!(
                run_isolated_steps(&ctx, &steps(serde_json::json!([{"type":"touch","path":p}])))
                    .is_err()
            );
        }
        let outside = tempfile::tempdir().unwrap();
        fs::write(outside.path().join("sentinel"), "unchanged").unwrap();
        fs::create_dir(root.join("share")).unwrap();
        std::os::unix::fs::symlink(outside.path(), root.join("share/link")).unwrap();
        for input in [
            serde_json::json!([{"type":"write","path":{"base":"share","path":"link/sentinel"},"content":"bad","overwrite":true}]),
            serde_json::json!([{"type":"copy","source":{"base":"prefix","path":"share"},"target":{"base":"prefix","path":"copied"},"recursive":true}]),
        ] {
            assert!(run_isolated_steps(&ctx, &steps(input)).is_err());
        }
        assert_eq!(
            fs::read_to_string(outside.path().join("sentinel")).unwrap(),
            "unchanged"
        );
    }
}
