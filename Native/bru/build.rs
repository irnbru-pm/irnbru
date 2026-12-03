use std::{path::PathBuf, process::Command};

fn output(command: &mut Command) -> String {
    let output = command.output().expect("could not run Swift build tool");
    assert!(
        output.status.success(),
        "{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout)
        .expect("build tool output is not UTF-8")
        .trim()
        .to_owned()
}

// Compile the reviewed source and completion snapshots into the worker. Only a
// matching signed archive manifest can select one of these resources.
fn embed_tap_resources() {
    let dir = PathBuf::from("src/tap/popular");
    println!("cargo:rerun-if-changed={}", dir.display());
    let out = PathBuf::from(std::env::var_os("OUT_DIR").unwrap());
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    files.sort();
    for (ext, reader, ty) in [
        ("rb", "include_str", "&str"),
        ("gz", "include_bytes", "&[u8]"),
    ] {
        let mut table = String::from("&[\n");
        for file in files
            .iter()
            .filter(|p| p.extension().is_some_and(|e| e == ext))
        {
            let name = file.file_stem().unwrap().to_str().unwrap();
            let path = file.canonicalize().unwrap();
            table.push_str(&format!("({name:?}, {reader}!({path:?}) as {ty}),\n"));
        }
        table.push(']');
        std::fs::write(out.join(format!("tap-{ext}.rs")), table).unwrap();
    }
}

fn main() {
    embed_tap_resources();
    println!("cargo:rerun-if-changed=src/packages.m");
    if std::env::var_os("CARGO_FEATURE_INTEGRATED").is_some() {
        cc::Build::new()
            .file("src/packages.m")
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .compile("bru_packages");
        println!("cargo:rustc-link-lib=framework=Foundation");
        let root = PathBuf::from(std::env::var_os("CARGO_MANIFEST_DIR").unwrap())
            .join("../..")
            .canonicalize()
            .unwrap();
        for path in [
            "Package.swift",
            "Package.resolved",
            "Sources/IrnBruScriptRunner",
            "Sources/IrnBruCore",
            "Sources/IrnBruAuthorization",
            "Sources/CProcessInfo",
        ] {
            println!("cargo:rerun-if-changed={}", root.join(path).display());
        }
        let arch = match std::env::var("CARGO_CFG_TARGET_ARCH").unwrap().as_str() {
            "aarch64" => "arm64",
            "x86_64" => "x86_64",
            _ => panic!("bru requires a macOS architecture"),
        };
        let mut swift = Command::new("swift");
        swift
            .arg("build")
            .arg("--package-path")
            .arg(&root)
            .arg("--scratch-path")
            .arg(root.join("Build/script-runner"))
            .args([
                "-c",
                "release",
                "--arch",
                arch,
                "--product",
                "IrnBruScriptRunner",
            ]);
        output(&mut swift);
        let bin = output(swift.arg("--show-bin-path"));
        println!("cargo:rustc-link-search=native={bin}");
        println!("cargo:rustc-link-lib=static=IrnBruScriptRunner");
        println!("cargo:rustc-link-lib=bsm");
        let compiler = PathBuf::from(output(Command::new("xcrun").args(["--find", "swiftc"])));
        let runtime = compiler
            .parent()
            .unwrap()
            .parent()
            .unwrap()
            .join("lib/swift/macosx");
        println!("cargo:rustc-link-search=native={}", runtime.display());
        let sdk = output(Command::new("xcrun").arg("--show-sdk-path"));
        println!("cargo:rustc-link-search=native={sdk}/usr/lib/swift");
        println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
        println!("cargo:rustc-link-arg=-mmacosx-version-min=27.0");
    }
}
