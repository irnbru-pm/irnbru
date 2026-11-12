//! Declarative file preparation confined to one unpublished keg. Never executes commands.
use super::{PostInstallContext, StepError, StepFailure, guard_holds, steps, template};
use std::{
    collections::HashMap,
    fs,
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
    if expanded.contains(['*', '?', '[', '{', '\0']) {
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
        StepAction::Remove {
            paths,
            sudo: Sudo::Never,
            ..
        } => {
            for p in paths {
                path(ctx, p)?;
            }
        }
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
fn check(root: &Path, value: &Path) -> Result<(), StepError> {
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
        let mut operands = Vec::new();
        match &step.action {
            StepAction::Mkdir { path }
            | StepAction::MkdirP { path }
            | StepAction::Touch { path }
            | StepAction::Write { path, .. }
            | StepAction::Inreplace { path, .. } => operands.push(path),
            StepAction::Copy { source, target, .. }
            | StepAction::Move { source, target, .. }
            | StepAction::MoveChildren { source, target } => {
                operands.push(source);
                operands.push(target);
            }
            StepAction::Remove { paths, .. } => operands.extend(paths),
            StepAction::Warn { .. } => {}
            _ => return Err(fail(unsupported())),
        }
        for p in operands {
            check(&ctx.keg, Path::new(&p.path)).map_err(fail)?;
        }
        if let Some(notice) = steps::run_step(ctx, &step.action).map_err(fail)? {
            notices.push(notice);
        }
    }
    Ok(notices)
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
