//! Read additional archive formats through macOS libarchive. It never creates paths:
//! the worker owns every output file and applies the same payload limits as for tar.
use crate::Result;
use std::{
    ffi::{CStr, c_char, c_int, c_void},
    fs::{self, File},
    io::{self, Read, Seek},
    os::{fd::AsRawFd, unix::fs::PermissionsExt},
    path::Path,
};

#[link(name = "archive")]
unsafe extern "C" {
    fn archive_read_new() -> *mut c_void;
    fn archive_read_free(a: *mut c_void) -> c_int;
    fn archive_read_support_filter_by_code(a: *mut c_void, code: c_int) -> c_int;
    fn archive_read_support_format_raw(a: *mut c_void) -> c_int;
    fn archive_read_support_format_by_code(a: *mut c_void, code: c_int) -> c_int;
    fn archive_read_open_fd(a: *mut c_void, fd: c_int, block: usize) -> c_int;
    fn archive_read_next_header(a: *mut c_void, e: *mut *mut c_void) -> c_int;
    fn archive_read_data(a: *mut c_void, buf: *mut u8, size: usize) -> isize;
    fn archive_error_string(a: *mut c_void) -> *const c_char;
    fn archive_entry_pathname(e: *mut c_void) -> *const c_char;
    fn archive_entry_filetype(e: *mut c_void) -> libc::mode_t;
    fn archive_entry_perm(e: *mut c_void) -> libc::mode_t;
    fn archive_entry_hardlink(e: *mut c_void) -> *const c_char;
}

struct Reader {
    handle: *mut c_void,
    file: File,
}
impl Drop for Reader {
    fn drop(&mut self) {
        unsafe {
            archive_read_free(self.handle);
        }
    }
}
impl Reader {
    fn new(file: File) -> Result<Self> {
        let handle = unsafe { archive_read_new() };
        if handle.is_null() {
            return Err("cannot allocate archive reader".into());
        }
        Ok(Self { handle, file })
    }
    fn error(&self) -> io::Error {
        let text = unsafe { archive_error_string(self.handle) };
        if text.is_null() {
            return io::Error::other("archive decoding failed");
        }
        io::Error::other(
            unsafe { CStr::from_ptr(text) }
                .to_string_lossy()
                .into_owned(),
        )
    }
    fn check(&self, status: c_int) -> Result<()> {
        if status != 0 {
            return Err(self.error().into());
        }
        Ok(())
    }
    fn open(&self) -> Result<()> {
        self.check(unsafe { archive_read_open_fd(self.handle, self.file.as_raw_fd(), 65536) })
    }
    fn next(&self) -> Result<Option<*mut c_void>> {
        let mut entry = std::ptr::null_mut();
        let status = unsafe { archive_read_next_header(self.handle, &mut entry) };
        if status == 1 {
            return Ok(None);
        } // ARCHIVE_EOF
        self.check(status)?;
        Ok(Some(entry))
    }
}
impl Read for Reader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = unsafe { archive_read_data(self.handle, buf.as_mut_ptr(), buf.len()) };
        usize::try_from(n).map_err(|_| self.error())
    }
}

// libarchive's stable public ARCHIVE_FILTER constants. A non-native filter returns
// ARCHIVE_WARN when it would need an external command; never open that reader.
fn filter(bytes: &[u8], name: &str) -> Option<i32> {
    if bytes.starts_with(b"\x1f\x8b") {
        Some(1)
    } else if bytes.starts_with(b"BZh") {
        Some(2)
    } else if bytes.starts_with(b"\x1f\x9d") {
        Some(3)
    } else if bytes.starts_with(b"\xfd7zXZ\0") {
        Some(6)
    } else if bytes.starts_with(b"LZIP") {
        Some(9)
    } else if bytes.starts_with(b"\x28\xb5\x2f\xfd") {
        Some(14)
    } else if name.ends_with(".lzma") || name.ends_with(".tlzma") {
        Some(5)
    } else {
        None
    }
}
pub(super) fn extract(mut file: File, dest: &Path, url: &str, links: bool) -> Result<()> {
    let mut magic = [0; 512];
    let size = file.read(&mut magic)?;
    file.rewind()?;
    let url = reqwest::Url::parse(url)?;
    let name = url
        .path_segments()
        .and_then(|mut p| p.next_back())
        .ok_or("missing archive name")?;
    // Keep the raw tar header validator, including its PAX and link checks.
    if let Some(codec) = filter(&magic[..size], name) {
        // XZ, LZMA and Zstandard permit large decoder dictionaries independent of
        // output length. Bound those allocations as well as the expanded byte count.
        let mut reader: Box<dyn Read> = match codec {
            1 => Box::new(flate2::read::MultiGzDecoder::new(file)),
            5 | 6 => {
                let stream = if codec == 5 {
                    xz2::stream::Stream::new_lzma_decoder(128 << 20)?
                } else {
                    xz2::stream::Stream::new_stream_decoder(128 << 20, xz2::stream::CONCATENATED)?
                };
                Box::new(xz2::read::XzDecoder::new_stream(file, stream))
            }
            14 => {
                let mut decoder = zstd::stream::read::Decoder::new(file)?;
                decoder.window_log_max(27)?;
                Box::new(decoder)
            }
            _ => {
                let reader = Reader::new(file)?;
                reader
                    .check(unsafe { archive_read_support_filter_by_code(reader.handle, codec) })?;
                reader.check(unsafe { archive_read_support_format_raw(reader.handle) })?;
                reader.open()?;
                reader.next()?.ok_or("empty compressed payload")?;
                Box::new(reader)
            }
        };
        let mut decoded = tempfile::tempfile_in(dest.parent().ok_or("missing build workspace")?)?;
        const LIMIT: u64 = super::homebrew::MAX_EXPANDED_BYTES + (16 << 20);
        if io::copy(&mut (&mut reader).take(LIMIT + 1), &mut decoded)? > LIMIT {
            return Err("oversized decompressed archive".into());
        }
        decoded.rewind()?;
        let n = decoded.read(&mut magic)?;
        decoded.rewind()?;
        if magic[..n].get(257..262) == Some(b"ustar")
            || name.contains(".tar.")
            || [".tgz", ".txz", ".tbz", ".tbz2", ".tlzma", ".crate"]
                .iter()
                .any(|s| name.ends_with(s))
        {
            return super::homebrew::extract_tar_stream(decoded, dest, None, links);
        }
        let (basename, _) = name
            .rsplit_once('.')
            .ok_or("compressed file has no basename")?;
        crate::catalog::component(basename)?;
        if decoded.metadata()?.len() > zb_io::extraction::MAX_BOTTLE_FILE_BYTES {
            return Err("oversized compressed file payload".into());
        }
        io::copy(&mut decoded, &mut File::create_new(dest.join(basename))?)?;
        return Ok(());
    }
    if magic[..size].get(257..262) == Some(b"ustar") || name.ends_with(".tar") {
        return super::homebrew::extract_tar_stream(file, dest, None, links);
    }
    let mut reader = Reader::new(file)?;
    // Only in-process file containers. In particular, never enable mtree, which
    // can refer to unrelated files on the host, or spawn external unpackers.
    for format in [
        0x70000, 0x100000, 0xa0000, 0xb0000, 0xc0000, 0xd0000, 0xe0000, 0x10000, 0x40000,
    ] {
        reader.check(unsafe { archive_read_support_format_by_code(reader.handle, format) })?;
    }
    reader.open()?;
    let mut total = 0u64;
    let mut count = 0;
    while let Some(entry) = reader.next()? {
        count += 1;
        if count > super::homebrew::MAX_ARCHIVE_MEMBERS {
            return Err("too many archive members".into());
        }
        let path = unsafe { archive_entry_pathname(entry) };
        if path.is_null() {
            return Err("missing archive member name".into());
        }
        let path = unsafe { CStr::from_ptr(path) }
            .to_str()?
            .trim_end_matches('/');
        let path = path.strip_prefix("./").unwrap_or(path);
        let kind = unsafe { archive_entry_filetype(entry) };
        if path == "." && kind == libc::S_IFDIR {
            continue;
        }
        if !crate::preparation::safe_path(path)
            || path.split('/').count() > super::homebrew::MAX_PATH_DEPTH
            || !unsafe { archive_entry_hardlink(entry) }.is_null()
        {
            return Err("unsafe archive member".into());
        }
        let target = dest.join(path);
        if kind == libc::S_IFDIR {
            fs::create_dir_all(target)?;
            continue;
        }
        if kind != libc::S_IFREG {
            return Err("unsupported archive member type".into());
        }
        fs::create_dir_all(target.parent().unwrap())?;
        let mut output = File::create_new(target)?;
        let limit = zb_io::extraction::MAX_BOTTLE_FILE_BYTES.min(super::homebrew::MAX_EXPANDED_BYTES - total);
        let n = io::copy(&mut (&mut reader).take(limit + 1), &mut output)?;
        if n > limit {
            return Err("oversized archive payload".into());
        }
        total += n;
        let mode = if unsafe { archive_entry_perm(entry) } & 0o111 != 0 {
            0o755
        } else {
            0o644
        };
        output.set_permissions(fs::Permissions::from_mode(mode))?;
    }
    if count == 0 {
        return Err("empty or unsupported archive".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    #[test]
    fn reads_regular_members_from_native_containers_and_compressed_tar() {
        let work = tempfile::tempdir().unwrap();
        fs::write(work.path().join("payload"), "test").unwrap();
        for (i, flags) in [
            vec!["--format", "cpio"],
            vec!["--format", "7zip"],
            vec!["--format", "xar"],
            vec!["--format", "ustar"],
            vec!["-J"],
            vec!["-j"],
            vec!["--zstd"],
        ]
        .into_iter()
        .enumerate()
        {
            let archive = work.path().join(format!("test-{i}"));
            assert!(
                Command::new("/usr/bin/tar")
                    .args(flags)
                    .arg("-cf")
                    .arg(&archive)
                    .arg("-C")
                    .arg(work.path())
                    .arg("payload")
                    .status()
                    .unwrap()
                    .success()
            );
            let output = work.path().join(format!("out-{i}"));
            fs::create_dir(&output).unwrap();
            extract(
                File::open(archive).unwrap(),
                &output,
                "https://example.org/archive",
                false,
            )
            .unwrap();
            assert_eq!(fs::read(output.join("payload")).unwrap(), b"test");
        }
    }
}
