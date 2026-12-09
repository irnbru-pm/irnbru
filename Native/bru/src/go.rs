pub(crate) const COMPILER: &str = "/opt/bru/opt/go/libexec/bin/go";
pub(crate) const PACKAGE_INDEX: &str = "https://pkg.go.dev/";

pub(crate) fn package_path(path: &str) -> bool {
    path.len() <= 1024
        && path
            .split('/')
            .next()
            .is_some_and(|host| host.contains('.') && !host.starts_with(['.', '-']))
        && path.split('/').all(|part| {
            !part.is_empty()
                && !matches!(part, "." | "..")
                && !part.contains("...")
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-~+".contains(&b))
        })
}

pub(crate) fn versioned_package(spec: &str) -> Option<&str> {
    let (path, version) = spec.split_once('@')?;
    (package_path(path)
        && !version.is_empty()
        && version.len() <= 512
        && version
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-~+/".contains(&b)))
    .then_some(path)
}

pub(crate) fn store_name(path: &str) -> String {
    format!("go.{}", crate::preparation::hash(path.as_bytes()))
}
