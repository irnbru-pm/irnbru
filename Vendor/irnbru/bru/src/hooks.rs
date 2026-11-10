use crate::{catalog::Package, manager::Result};
use serde_json::Value;
use std::path::Path;

/// Package-specific outputs stay in the inactive keg until the manager links them.
pub fn package_steps(package: &Package, keg: &Path) -> Result<Value> {
    let mut steps = crate::services::package_steps(package, keg)?;
    if package.formula.name == "gdk-pixbuf"
        && let Some(steps) = steps.as_array_mut()
    {
        for step in steps {
            if step["type"] == "gdk_pixbuf_query_loaders" {
                // Query the staged loaders; activation publishes the resulting cache.
                *step = serde_json::json!({
                    "type": "run",
                    "command": {"base": "bin", "path": "gdk-pixbuf-query-loaders"},
                    "env": {
                        "DYLD_LIBRARY_PATH": "{{lib}}",
                        "GDK_PIXBUF_MODULEDIR": "{{lib}}/gdk-pixbuf-2.0/2.10.0/loaders"
                    },
                    "stdout_path": {"base": "lib", "path": "gdk-pixbuf-2.0/2.10.0/loaders.cache"}
                });
            }
        }
    }
    if matches!(
        package.formula.name.as_str(),
        "ca-certificates" | "openssl@3" | "openssl@4"
    ) {
        rewrite(&mut steps, "{{pkgetc}}", "{{prefix}}/etc/{{formula_name}}");
    }
    if matches!(package.formula.name.as_str(), "openssl@3" | "openssl@4") {
        rewrite(
            &mut steps,
            "{{etc}}/ca-certificates/cert.pem",
            "{{HOMEBREW_PREFIX}}/opt/ca-certificates/etc/ca-certificates/cert.pem",
        );
    }
    if package.formula.name == "node" {
        rewrite(&mut steps, "{{HOMEBREW_PREFIX}}", "{{prefix}}");
        if let Some(steps) = steps.as_array_mut() {
            for step in steps {
                // Keep npm's existing payload and expose it inside this keg;
                // copying it would need chmod, which the sandbox forbids.
                if step["type"] == "copy"
                    && step["source"]["path"] == "{{libexec}}/lib/node_modules/npm"
                    && step["target"]["path"] == "{{prefix}}/lib/node_modules"
                {
                    step["type"] = "symlink".into();
                    step["target"]["path"] = "{{prefix}}/lib/node_modules/npm".into();
                }
            }
        }
    }
    Ok(steps)
}

fn rewrite(value: &mut Value, from: &str, to: &str) {
    match value {
        Value::String(text) => *text = text.replace(from, to),
        Value::Array(items) => {
            for item in items {
                rewrite(item, from, to);
            }
        }
        Value::Object(fields) => {
            for field in fields.values_mut() {
                rewrite(field, from, to);
            }
        }
        _ => (),
    }
}
