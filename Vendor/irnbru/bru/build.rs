fn main() {
    println!("cargo:rerun-if-changed=src/vault.c");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        cc::Build::new()
            .file("src/vault.c")
            .flag("-fblocks")
            .compile("bru_vault");
    }
}
