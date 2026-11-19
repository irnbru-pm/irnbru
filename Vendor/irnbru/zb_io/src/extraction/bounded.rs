//! Resource bounds for the integrated bottle worker, enforced before tar allocates
//! extension metadata or writes entry data. The legacy extractor is unchanged.
use std::cell::Cell;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Component, Path};
use zb_core::Error;

#[derive(Clone, Copy, Debug)]
pub(crate) struct BottleLimits {
    pub compressed: u64,
    pub expanded: u64,
    pub file: u64,
    pub entries: u64,
}
impl Default for BottleLimits {
    fn default() -> Self {
        Self {
            compressed: 1024 * 1024 * 1024,
            expanded: 2 * 1024 * 1024 * 1024 + 64 * 1024 * 1024,
            file: super::MAX_BOTTLE_FILE_BYTES,
            entries: 64_000,
        }
    }
}
fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

// Read headers separately, so tar never sees a size before it passes the budget.
// Charge materialized hard links to the same expanded-byte budget as archive data.
struct Budget<'a, R> {
    input: R,
    limits: BottleLimits,
    header: [u8; 512],
    position: usize,
    payload: u64,
    extension: io::Cursor<Vec<u8>>,
    total: &'a Cell<u64>,
    entries: u64,
    ended: bool,
    cancelled: fn() -> bool,
}
impl<R: Read> Read for Budget<'_, R> {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        if (self.cancelled)() {
            return Err(io::Error::other("operation cancelled"));
        }
        if out.is_empty() {
            return Ok(0);
        }
        if self.position < 512 {
            let count = out.len().min(512 - self.position);
            out[..count].copy_from_slice(&self.header[self.position..self.position + count]);
            self.position += count;
            return Ok(count);
        }
        if self.extension.position() < self.extension.get_ref().len() as u64 {
            return self.extension.read(out);
        }
        if self.payload > 0 {
            let count = out.len().min(self.payload as usize);
            let read = self.input.read(&mut out[..count])?;
            if read == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            self.payload -= read as u64;
            return Ok(read);
        }
        if self.ended {
            return Ok(0);
        }
        self.input.read_exact(&mut self.header)?;
        charge(self.total, 512, self.limits.expanded)?;
        if self.header.iter().all(|byte| *byte == 0) {
            self.ended = true;
        } else {
            let header = tar::Header::from_byte_slice(&self.header);
            let kind = header.entry_type();
            let size = header.size()?;
            let extension =
                kind.is_gnu_longname() || kind.is_gnu_longlink() || kind.is_pax_local_extensions();
            let limit = if extension {
                16 * 1024
            } else if kind.is_file() {
                self.limits.file
            } else if kind.is_dir() || kind.is_symlink() || kind.is_hard_link() {
                0
            } else {
                return Err(invalid(&format!(
                    "unsupported bottle entry type {:?} at {:?}",
                    kind,
                    header.path()?
                )));
            };
            if size > limit {
                return Err(invalid(&format!(
                    "bottle entry {:?} is {size} bytes; limit is {limit} bytes",
                    header.path()?
                )));
            }
            self.entries += 1;
            if self.entries > self.limits.entries {
                return Err(invalid("bottle exceeds entry limit"));
            }
            self.payload = size
                .checked_add(511)
                .ok_or_else(|| invalid("archive size overflow"))?
                / 512
                * 512;
            charge(self.total, self.payload, self.limits.expanded)?;
            if kind.is_pax_local_extensions() {
                let mut bytes = vec![0; self.payload as usize];
                self.input.read_exact(&mut bytes)?;
                for field in tar::PaxExtensions::new(&bytes[..size as usize]) {
                    let field = field?;
                    let key = field.key().map_err(|_| invalid("non-UTF8 pax key"))?;
                    if key == "size" || key.starts_with("GNU.sparse.") {
                        return Err(invalid(
                            "pax size overrides and sparse entries are unsupported",
                        ));
                    }
                }
                self.extension = io::Cursor::new(bytes);
                self.payload = 0;
            }
        }
        self.position = 0;
        self.read(out)
    }
}

fn charge(total: &Cell<u64>, bytes: u64, limit: u64) -> io::Result<()> {
    let next = total
        .get()
        .checked_add(bytes)
        .filter(|n| *n <= limit)
        .ok_or_else(|| invalid("bottle exceeds expanded size limit"))?;
    total.set(next);
    Ok(())
}

// The destination is a fresh, private extraction directory. Accept only an
// already extracted regular file and never traverse an archive-created symlink.
fn materialize_link(
    root: &Path,
    path: &Path,
    target: &Path,
    limits: BottleLimits,
    total: &Cell<u64>,
) -> io::Result<()> {
    for relative in [path, target] {
        if relative.as_os_str().is_empty()
            || !relative
                .components()
                .all(|c| matches!(c, Component::Normal(_) | Component::CurDir))
        {
            return Err(invalid("invalid bottle hard link path"));
        }
    }
    let source = root.join(target);
    if source.canonicalize()? != source {
        return Err(invalid("redirected bottle hard link target"));
    }
    let metadata = fs::symlink_metadata(&source)?;
    if !metadata.is_file() || metadata.len() > limits.file {
        return Err(invalid("invalid bottle hard link target"));
    }
    charge(total, metadata.len(), limits.expanded)?;
    let mut parent = root.to_path_buf();
    for component in path
        .parent()
        .ok_or_else(|| invalid("missing link parent"))?
        .components()
    {
        parent.push(component);
        match fs::create_dir(&parent) {
            Ok(()) => {}
            Err(e)
                if e.kind() == io::ErrorKind::AlreadyExists
                    && fs::symlink_metadata(&parent)?.is_dir() => {}
            Err(e) => return Err(e),
        }
    }
    let mut input = File::open(source)?;
    let mut output = File::create_new(root.join(path))?;
    io::copy(&mut input, &mut output)?;
    output.set_permissions(metadata.permissions())
}

pub(crate) fn extract<R: Read>(
    reader: R,
    destination: &Path,
    limits: BottleLimits,
    cancelled: fn() -> bool,
) -> Result<(), Error> {
    // Reviewed core bottles use gzip. Do not silently fall back to decoders with
    // attacker-controlled memory windows until those have equivalent budgets.
    let decoder = flate2::read::GzDecoder::new(reader);
    let total = Cell::new(0);
    let bounded = Budget {
        input: decoder,
        limits,
        header: [0; 512],
        position: 512,
        payload: 0,
        extension: io::Cursor::new(Vec::new()),
        total: &total,
        entries: 0,
        ended: false,
        cancelled,
    };
    let root = destination
        .canonicalize()
        .map_err(Error::store("resolve bottle destination"))?;
    super::extract::unpack_tar(bounded, &root, |entry, path| {
        if !entry.header().entry_type().is_hard_link() {
            return Ok(false);
        }
        let target = entry
            .link_name()?
            .ok_or_else(|| invalid("missing bottle hard link target"))?;
        materialize_link(&root, path, &target, limits, &total)?;
        Ok(true)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn archive(entries: &[(&str, u64, tar::EntryType)]) -> Vec<u8> {
        let mut builder = tar::Builder::new(Vec::new());
        for (path, size, kind) in entries {
            let mut header = tar::Header::new_gnu();
            header.set_size(*size);
            header.set_mode(0o644);
            header.set_entry_type(*kind);
            header.set_cksum();
            builder
                .append_data(&mut header, path, io::repeat(42).take(*size))
                .unwrap();
        }
        builder.into_inner().unwrap()
    }
    fn unpack(bytes: Vec<u8>, limits: BottleLimits, dest: &Path) -> Result<(), Error> {
        use std::io::Write;
        let mut gzip = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        gzip.write_all(&bytes).unwrap();
        extract(&gzip.finish().unwrap()[..], dest, limits, || false)
    }
    #[test]
    fn rejects_oversized_file_before_creating_it() {
        let temp = tempfile::tempdir().unwrap();
        let limits = BottleLimits {
            file: 4,
            ..Default::default()
        };
        assert!(
            unpack(
                archive(&[("large", 5, tar::EntryType::Regular)]),
                limits,
                temp.path()
            )
            .is_err()
        );
        assert!(!temp.path().join("large").exists());
    }
    #[test]
    fn rejects_count_and_expanded_budget_before_next_entry() {
        for limits in [
            BottleLimits {
                entries: 1,
                ..Default::default()
            },
            BottleLimits {
                expanded: 1024,
                ..Default::default()
            },
        ] {
            let temp = tempfile::tempdir().unwrap();
            assert!(
                unpack(
                    archive(&[
                        ("one", 1, tar::EntryType::Regular),
                        ("two", 1, tar::EntryType::Regular)
                    ]),
                    limits,
                    temp.path()
                )
                .is_err()
            );
            assert!(!temp.path().join("two").exists());
        }
    }
    #[test]
    fn rejects_large_metadata_and_special_entries() {
        for (kind, size) in [
            (tar::EntryType::GNULongName, 16385),
            (tar::EntryType::Link, 0),
            (tar::EntryType::Fifo, 0),
            (tar::EntryType::GNUSparse, 0),
        ] {
            let temp = tempfile::tempdir().unwrap();
            assert!(
                unpack(
                    archive(&[("bad", size, kind)]),
                    Default::default(),
                    temp.path()
                )
                .is_err()
            );
            assert!(std::fs::read_dir(temp.path()).unwrap().next().is_none());
        }
    }
    #[test]
    fn materialized_links_use_distinct_files_and_count_toward_the_budget() {
        use std::os::unix::fs::MetadataExt;
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_size(5);
        header.set_mode(0o755);
        builder
            .append_data(&mut header, "pkg/bin/tool", &b"hello"[..])
            .unwrap();
        header.set_entry_type(tar::EntryType::Link);
        header.set_size(0);
        builder
            .append_link(&mut header, "pkg/bin/alias", "pkg/bin/tool")
            .unwrap();
        let bytes = builder.into_inner().unwrap();
        let dest = tempfile::tempdir().unwrap();
        unpack(bytes.clone(), Default::default(), dest.path()).unwrap();
        let original = fs::metadata(dest.path().join("pkg/bin/tool")).unwrap();
        let alias = dest.path().join("pkg/bin/alias");
        assert_eq!(fs::read(&alias).unwrap(), b"hello");
        assert_ne!(fs::metadata(alias).unwrap().ino(), original.ino());
        let dest = tempfile::tempdir().unwrap();
        // Two headers and one padded payload fit. The copied file does not.
        assert!(
            unpack(
                bytes,
                BottleLimits {
                    expanded: 1536,
                    ..Default::default()
                },
                dest.path()
            )
            .is_err()
        );
        assert!(!dest.path().join("pkg/bin/alias").exists());
    }
    #[test]
    fn rejects_pax_size_override_before_file_creation() {
        let temp = tempfile::tempdir().unwrap();
        let mut builder = tar::Builder::new(Vec::new());
        builder
            .append_pax_extensions([("size", b"999999999".as_slice())])
            .unwrap();
        let mut header = tar::Header::new_gnu();
        header.set_size(1);
        header.set_mode(0o644);
        header.set_cksum();
        builder
            .append_data(&mut header, "large", &b"x"[..])
            .unwrap();
        assert!(
            unpack(
                builder.into_inner().unwrap(),
                Default::default(),
                temp.path()
            )
            .is_err()
        );
        assert!(!temp.path().join("large").exists());
    }
    #[test]
    fn accepts_pax_path_metadata() {
        let temp = tempfile::tempdir().unwrap();
        let mut builder = tar::Builder::new(Vec::new());
        builder
            .append_pax_extensions([("path", b"renamed".as_slice())])
            .unwrap();
        let mut header = tar::Header::new_ustar();
        header.set_size(1);
        header.set_mode(0o644);
        header.set_cksum();
        builder
            .append_data(&mut header, "original", &b"x"[..])
            .unwrap();
        unpack(
            builder.into_inner().unwrap(),
            Default::default(),
            temp.path(),
        )
        .unwrap();
        assert_eq!(std::fs::read(temp.path().join("renamed")).unwrap(), b"x");
    }
    #[test]
    fn cancellation_stops_before_creating_files() {
        let temp = tempfile::tempdir().unwrap();
        assert!(extract(&b""[..], temp.path(), Default::default(), || true).is_err());
        assert!(std::fs::read_dir(temp.path()).unwrap().next().is_none());
    }
    #[test]
    fn cannot_write_through_an_archive_symlink() {
        let temp = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::write(outside.path().join("sentinel"), b"original").unwrap();
        let mut builder = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_entry_type(tar::EntryType::Symlink);
        header.set_size(0);
        header.set_mode(0o777);
        header.set_cksum();
        builder
            .append_link(&mut header, "escape", outside.path())
            .unwrap();
        let mut header = tar::Header::new_gnu();
        header.set_size(4);
        header.set_mode(0o644);
        header.set_cksum();
        builder
            .append_data(&mut header, "escape/sentinel", &b"evil"[..])
            .unwrap();
        assert!(
            unpack(
                builder.into_inner().unwrap(),
                Default::default(),
                temp.path()
            )
            .is_err()
        );
        assert_eq!(
            std::fs::read(outside.path().join("sentinel")).unwrap(),
            b"original"
        );
    }
    #[test]
    fn preserves_long_paths_and_file_content() {
        let temp = tempfile::tempdir().unwrap();
        let path = format!("{}/file", "a".repeat(150));
        unpack(
            archive(&[(&path, 5, tar::EntryType::Regular)]),
            Default::default(),
            temp.path(),
        )
        .unwrap();
        assert_eq!(std::fs::read(temp.path().join(path)).unwrap(), vec![42; 5]);
    }
}
