use std::{env, fs, path::PathBuf};
fn main() {
    println!("cargo:rerun-if-changed=src/packages.m");
    println!("cargo:rerun-if-env-changed=IRNBRU_BRU_COMPONENT_VERSION");
    if let Ok(version) = env::var("IRNBRU_BRU_COMPONENT_VERSION") {
        let version: u32 = version.parse().expect("invalid bru component version");
        assert!(version > 0);
        let plist = PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("bru-version.plist");
        fs::write(&plist, format!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>IrnBruComponentVersion</key><integer>{version}</integer></dict></plist>"
            )).expect("could not write bru version plist");
        println!(
            "cargo:rustc-link-arg-bin=bru=-Wl,-sectcreate,__TEXT,__info_plist,{}",
            plist.display()
        );
    }
    cc::Build::new()
        .file("src/packages.m")
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .compile("bru_packages");
    println!("cargo:rustc-link-lib=framework=Foundation");
    link_swift("IrnBruScriptRunner");
}
include!("../link-swift.rs");
