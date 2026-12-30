use std::{fs, path::Path};

pub const TAG: &str = "jdx-arm64";
pub const NOTICE: &str = "Install signed mise from jdx/mise. Tools installed through mise are outside IrnBru approval.";

pub fn stage(root: &Path, staged: &Path) -> std::io::Result<()> {
    // Exclude the build dependency file and Fish auto-activation hook.
    for (source, destination) in [
        ("bin/mise", "bin/mise"),
        ("LICENSE", "LICENSE"),
        ("man/man1/mise.1", "share/man/man1/mise.1"),
    ] {
        let path = staged.join(destination);
        fs::create_dir_all(path.parent().unwrap())?;
        fs::rename(root.join("mise").join(source), path)?;
    }
    fs::create_dir_all(staged.join("lib/mise"))?;
    fs::write(staged.join("lib/mise/mise-self-update-instructions.toml"),
        "message = \"Run bru upgrade mise\"\n")
}
