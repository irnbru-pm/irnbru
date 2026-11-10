fn main() {
    println!("cargo:rerun-if-changed=src/vault.c");
    println!("cargo:rerun-if-changed=src/packages.m");
    if std::env::var_os("CARGO_FEATURE_INTEGRATED").is_some() {
        cc::Build::new()
            .file("src/packages.m")
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .compile("bru_packages");
        println!("cargo:rustc-link-lib=framework=Foundation");
    }
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        cc::Build::new()
            .file("src/vault.c")
            .flag("-fblocks")
            .compile("bru_vault");
    }
}
