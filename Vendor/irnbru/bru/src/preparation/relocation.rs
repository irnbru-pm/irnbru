//! Resolve observed bottle paths against the dependency graph, never package names.
use super::Result;
use base64::Engine;
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::Path,
};

fn alias(target: &str) -> String {
    format!(
        "/opt/bru/pkg/.{}",
        base64::engine::general_purpose::URL_SAFE_NO_PAD
            .encode(&Sha256::digest(target.as_bytes())[..8])
    )
}

pub(super) fn mappings(
    root: &Path,
    output: &Path,
    closure: &BTreeSet<String>,
    generations: &BTreeMap<String, String>,
    build_prefix: &str,
    mappings: &mut Vec<(String, String)>,
) -> Result<Vec<String>> {
    let pattern = regex::bytes::Regex::new(&format!(
        r"(?:{}|/opt/bru|@@HOMEBREW_PREFIX@@|@@HOMEBREW_CELLAR@@)[A-Za-z0-9_@.+/{{}}-]*",
        regex::escape(build_prefix)
    ))?;
    let mut observed = BTreeMap::<String, bool>::new();
    for entry in walkdir::WalkDir::new(root).follow_links(false) {
        let entry = entry?;
        let bytes = if entry.file_type().is_file() {
            fs::read(entry.path())?
        } else {
            continue;
        };
        let binary = bytes.starts_with(&[0xcf, 0xfa, 0xed, 0xfe])
            || bytes.starts_with(&[0xca, 0xfe, 0xba, 0xbe]);
        for value in pattern.find_iter(&bytes) {
            let value = std::str::from_utf8(value.as_bytes())?
                .trim_end_matches('/')
                .to_string();
            *observed.entry(value).or_default() |= binary;
        }
    }
    let mut aliases = BTreeSet::new();
    let mut exact = Vec::new();
    for (old, binary) in observed {
        if ["/etc", "/var"].iter().any(|suffix| {
            [build_prefix, "/opt/bru", "@@HOMEBREW_PREFIX@@"]
                .iter()
                .any(|prefix| {
                    old == format!("{prefix}{suffix}")
                        || old.starts_with(&format!("{prefix}{suffix}/"))
                })
        }) {
            continue;
        }
        let mut target = mappings
            .iter()
            .filter_map(|(from, to)| {
                old.strip_prefix(from)
                    .filter(|rest| rest.is_empty() || rest.starts_with('/'))
                    .map(|rest| (from.len(), format!("{to}{rest}")))
            })
            .max_by_key(|(len, _)| *len)
            .map(|(_, to)| to);
        if target.is_none() {
            for name in closure {
                for prefix in [build_prefix, "/opt/bru", "@@HOMEBREW_PREFIX@@"] {
                    for store in ["Cellar", "pkg"] {
                        if let Some(rest) = old.strip_prefix(&format!("{prefix}/{store}/{name}/")) {
                            let (_, suffix) = rest.split_once('/').unwrap_or((rest, ""));
                            target = Some(format!(
                                "/opt/bru/pkg/{name}/{}{}",
                                generations[name],
                                if suffix.is_empty() {
                                    String::new()
                                } else {
                                    format!("/{suffix}")
                                }
                            ));
                        }
                    }
                }
            }
        }
        if target.is_none() {
            let relative = [build_prefix, "/opt/bru", "@@HOMEBREW_PREFIX@@"]
                .iter()
                .find_map(|p| old.strip_prefix(&format!("{p}/")));
            if let Some(relative) = relative {
                let candidates: Vec<_> = closure
                    .iter()
                    .filter_map(|name| {
                        let generation = &generations[name];
                        let prepared = output.join("pkg").join(name).join(generation);
                        let staged = output.join(format!("prepare-{name}"));
                        let source = if prepared.exists() { prepared } else { staged };
                        fs::symlink_metadata(source.join(relative))
                            .ok()
                            .map(|_| format!("/opt/bru/pkg/{name}/{generation}/{relative}"))
                    })
                    .collect();
                if candidates.len() == 1 {
                    target = candidates.into_iter().next();
                }
            }
        }
        if let Some(target) = target {
            if binary && target.len() > old.len() {
                let alias = alias(&target);
                if alias.len() > old.len() {
                    return Err(
                        format!("compiled path has insufficient relocation space: {old}").into(),
                    );
                }
                aliases.insert(target);
                // Leading slash padding preserves offsets without adding a trailing slash to files.
                exact.push((
                    old.clone(),
                    format!("{}{alias}", "/".repeat(old.len() - alias.len())),
                ));
            } else {
                exact.push((old.clone(), target.clone()));
                if old.ends_with(".dylib") {
                    exact.push((format!("-l{old}"), target));
                }
            }
        }
    }
    mappings.extend(exact);
    mappings.sort_by(|a, b| b.0.len().cmp(&a.0.len()));
    mappings.dedup_by(|a, b| a.0 == b.0 && a.1 == b.1);
    Ok(aliases.into_iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn compiled_paths_use_stable_aliases_and_text_uses_full_generations() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().join("prepare-example");
        fs::create_dir(&root).unwrap();
        let old = "/opt/homebrew/Cellar/dependency/1/lib/modules";
        let mut binary = vec![0xcf, 0xfa, 0xed, 0xfe, 0];
        binary.extend_from_slice(old.as_bytes());
        binary.push(0);
        fs::write(root.join("binary"), binary).unwrap();
        let generation = "a".repeat(64);
        let target = format!("/opt/bru/pkg/dependency/{generation}/lib/modules");
        let mut replacements = vec![(
            "/opt/homebrew/Cellar/dependency/1".into(),
            format!("/opt/bru/pkg/dependency/{generation}"),
        )];
        let aliases = mappings(
            &root,
            tmp.path(),
            &BTreeSet::from(["dependency".into()]),
            &BTreeMap::from([("dependency".into(), generation)]),
            "/opt/homebrew",
            &mut replacements,
        )
        .unwrap();
        assert_eq!(aliases, vec![target.clone()]);
        let replacement = &replacements.iter().find(|(from, _)| from == old).unwrap().1;
        assert_eq!(replacement.len(), old.len());
        assert_eq!(
            replacement.trim_start_matches('/'),
            alias(&target).trim_start_matches('/')
        );
        assert!(!replacement.ends_with('/'));
    }
}
