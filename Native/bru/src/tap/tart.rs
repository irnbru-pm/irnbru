use super::{Result, copy_binary};
use std::{
    collections::BTreeSet,
    fs::{self, File, Permissions},
    io::Write,
    os::unix::fs::PermissionsExt,
    path::Path,
};
const BIN: &str = "libexec/tart.app/Contents/MacOS/tart";
const MEMBERS: [&str; 7] = [
    "LICENSE",
    "tart.app/Contents/Info.plist",
    "tart.app/Contents/Resources/Assets.car",
    "tart.app/Contents/Resources/UPW Tart.icns",
    "tart.app/Contents/_CodeSignature/CodeResources",
    "tart.app/Contents/embedded.provisionprofile",
    "tart.app/Contents/MacOS/tart",
];

pub(super) fn install_bundle(download: File, stage: &Path) -> Result<()> {
    let mut remaining = BTreeSet::from(MEMBERS);
    let mut total = 0u64;
    for member in tar::Archive::new(flate2::read::GzDecoder::new(download))
        .entries()?
        .raw(true)
    {
        let member = member?;
        let bytes = member.path_bytes();
        let path = std::str::from_utf8(&bytes)?;
        if !member.header().entry_type().is_file() || !remaining.remove(path) {
            return Err("unexpected Tart archive member".into());
        }
        let dest = stage.join("libexec").join(path);
        let executable = dest == stage.join(BIN);
        let mode = if executable { 0o755 } else { 0o644 };
        let size = member.size();
        total = total.checked_add(size).ok_or("archive size overflow")?;
        if member.header().mode()? & 0o7777 != mode || total > 256 * 1024 * 1024 {
            return Err("unexpected Tart archive size or mode".into());
        }
        fs::create_dir_all(dest.parent().unwrap())?;
        let mut file = File::create_new(dest)?;
        copy_binary(member, size, &mut file)?;
        file.set_permissions(Permissions::from_mode(mode))?;
    }
    if !remaining.is_empty() {
        return Err("incomplete Tart release".into());
    }
    fs::create_dir(stage.join("bin"))?;
    let mut wrapper = File::create_new(stage.join("bin/tart"))?;
    writeln!(
        wrapper,
        "#!/bin/bash\nexec \"/opt/bru/opt/tap.openai.tart/{BIN}\" \"$@\""
    )?;
    wrapper.set_permissions(Permissions::from_mode(0o755))?;
    Ok(())
}
