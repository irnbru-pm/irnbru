//! Resource bounds for the integrated bottle worker, enforced before tar allocates
//! extension metadata or writes entry data. The legacy extractor is unchanged.
use std::io::{self, Read};
use std::path::Path;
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
            file: 256 * 1024 * 1024,
            entries: 64_000,
        }
    }
}
fn invalid(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

// Read headers separately, so tar never sees a size before it passes the budget.
// Extensions remain interpreted by tar; sparse/special/hard-linked entries are
// unsupported rather than allowed to bypass logical-size accounting.
struct Budget<R> {
    input: R,
    limits: BottleLimits,
    header: [u8; 512],
    position: usize,
    payload: u64,
    extension: io::Cursor<Vec<u8>>,
    total: u64,
    entries: u64,
    ended: bool,
    cancelled: fn() -> bool,
}
impl<R: Read> Read for Budget<R> {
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
        self.total = self
            .total
            .checked_add(512)
            .ok_or_else(|| invalid("archive size overflow"))?;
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
            } else if kind.is_dir() || kind.is_symlink() {
                0
            } else {
                return Err(invalid("unsupported bottle entry type"));
            };
            if size > limit {
                return Err(invalid("bottle entry exceeds size limit"));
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
            self.total = self
                .total
                .checked_add(self.payload)
                .ok_or_else(|| invalid("archive size overflow"))?;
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
        if self.total > self.limits.expanded {
            return Err(invalid("bottle exceeds expanded size limit"));
        }
        self.position = 0;
        self.read(out)
    }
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
    let bounded = Budget {
        input: decoder,
        limits,
        header: [0; 512],
        position: 512,
        payload: 0,
        extension: io::Cursor::new(Vec::new()),
        total: 0,
        entries: 0,
        ended: false,
        cancelled,
    };
    super::extract::extract_tar_archive(bounded, destination)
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
