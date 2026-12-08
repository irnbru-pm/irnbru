//! Keep PHP archives valid after their contents are patched.
//!
//! A phar ends with a hash of everything before it, followed by a 4-byte
//! little-endian signature type and the magic `GBMB`. Homebrew bottles can
//! ship phars with `@@HOMEBREW_PREFIX@@` placeholders inside (composer does),
//! so the hash only matches once the placeholders are replaced with the exact
//! prefix the phar was built with. Any other prefix breaks the signature and
//! PHP refuses to load the archive.

use sha2::{Digest, Sha256, Sha512};
use std::{fs, io, path::Path};

use super::text::{replace_all, write_preserving_mode};

const MAGIC: &[u8] = b"GBMB";
const SHA256: u32 = 0x0003;
const SHA512: u32 = 0x0004;
const HALT: &[u8] = b"__HALT_COMPILER();";

/// Homebrew replaces prefixes inside Composer's PHAR without updating its manifest.
/// Restore the original archive first, then change uncompressed members in place.
pub fn relocate_bottled_phar(path: &Path, build_prefix: &str, prefix: &str) -> io::Result<()> {
    let input = fs::read(path)?;
    let Some(original) = replace_all(&input, b"@@HOMEBREW_PREFIX@@", build_prefix.as_bytes())
    else {
        return Ok(());
    };
    let invalid = || io::Error::new(io::ErrorKind::InvalidData, "cannot relocate bottled PHAR");
    let padding = build_prefix
        .len()
        .checked_sub(prefix.len())
        .ok_or_else(invalid)?;
    let padded = format!("{prefix}{}", "/".repeat(padding));
    let updated = relocate_archive(original, build_prefix.as_bytes(), padded.as_bytes())
        .ok_or_else(invalid)?;
    write_preserving_mode(path, &updated)
}

fn relocate_archive(mut archive: Vec<u8>, old: &[u8], new: &[u8]) -> Option<Vec<u8>> {
    let (body, _) = signature_offsets(&archive)?;
    if resign(&archive).is_some() || old.len() != new.len() {
        return None;
    }
    let header = memchr::memmem::find(&archive[..body], HALT)? + HALT.len();
    let tail = archive.get(header..body)?;
    let mut rest = tail
        .strip_prefix(b" ?>\r\n")
        .or_else(|| tail.strip_prefix(b" ?>\n"))
        .unwrap_or(tail);
    let size = take_u32(&mut rest)? as usize;
    let (mut manifest, contents) = rest.split_at_checked(size)?;
    let mut data_offset = body - contents.len();
    let count = take_u32(&mut manifest)?;
    manifest = manifest.get(6..)?; // API version and archive flags
    skip_field(&mut manifest)?; // alias
    skip_field(&mut manifest)?; // global metadata
    let mut edits = Vec::new();
    for _ in 0..count {
        skip_field(&mut manifest)?; // filename
        let uncompressed = take_u32(&mut manifest)? as usize;
        take_u32(&mut manifest)?; // timestamp
        let stored = take_u32(&mut manifest)? as usize;
        let crc_offset = body - contents.len() - manifest.len();
        let original_crc = take_u32(&mut manifest)?;
        let flags = take_u32(&mut manifest)?;
        skip_field(&mut manifest)?; // file metadata
        let end = data_offset.checked_add(stored)?;
        let member = archive.get(data_offset..end)?;
        if let Some(patched) = replace_all(member, old, new) {
            if stored != uncompressed || flags & 0x3000 != 0 || crc(member) != original_crc {
                return None;
            }
            edits.push((data_offset..end, crc_offset, patched));
        }
        data_offset = end;
    }
    if !manifest.is_empty() || data_offset != body || edits.is_empty() {
        return None;
    }
    for (range, offset, bytes) in edits {
        archive[offset..offset + 4].copy_from_slice(&crc(&bytes).to_le_bytes());
        archive[range].copy_from_slice(&bytes);
    }
    resign(&archive)
}

fn take_u32(input: &mut &[u8]) -> Option<u32> {
    let (field, rest) = input.split_at_checked(4)?;
    *input = rest;
    Some(u32::from_le_bytes(field.try_into().ok()?))
}

fn skip_field(input: &mut &[u8]) -> Option<()> {
    let size = take_u32(input)? as usize;
    *input = input.get(size..)?;
    Some(())
}

fn crc(bytes: &[u8]) -> u32 {
    let mut crc = flate2::Crc::new();
    crc.update(bytes);
    crc.sum()
}

/// If `data` is a phar signed with SHA-256 or SHA-512 whose hash no longer
/// matches its contents, return a copy with the hash recomputed. Returns
/// `None` for anything else, including phars that are already valid and
/// phars signed with algorithms we can't recompute (MD5, SHA-1, OpenSSL).
pub(crate) fn resign(data: &[u8]) -> Option<Vec<u8>> {
    let (body_len, trailer) = signature_offsets(data)?;
    let body = &data[..body_len];
    let hash = if trailer - body_len == 32 {
        Sha256::digest(body).to_vec()
    } else {
        Sha512::digest(body).to_vec()
    };
    if data[body_len..trailer] == hash[..] {
        return None;
    }

    let mut fixed = data.to_vec();
    fixed[body_len..trailer].copy_from_slice(&hash);
    Some(fixed)
}

fn signature_offsets(data: &[u8]) -> Option<(usize, usize)> {
    let trailer = data.len().checked_sub(8)?;
    if &data[trailer + 4..] != MAGIC {
        return None;
    }
    let kind = u32::from_le_bytes(data[trailer..trailer + 4].try_into().ok()?);
    let hash_len = match kind {
        SHA256 => 32,
        SHA512 => 64,
        _ => return None,
    };
    let body_len = trailer.checked_sub(hash_len)?;
    if memchr::memmem::find(&data[..body_len], HALT).is_none() {
        return None;
    }
    Some((body_len, trailer))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn phar(body: &[u8], kind: u32) -> Vec<u8> {
        let hash = match kind {
            SHA256 => Sha256::digest(body).to_vec(),
            _ => Sha512::digest(body).to_vec(),
        };
        let mut data = body.to_vec();
        data.extend_from_slice(&hash);
        data.extend_from_slice(&kind.to_le_bytes());
        data.extend_from_slice(MAGIC);
        data
    }

    const BODY: &[u8] = b"#!/usr/bin/env php\n<?php __HALT_COMPILER(); ?>\0\x01'@@HOMEBREW_PREFIX@@/etc/openssl@3/cert.pem'";

    fn patched(data: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        let (needle, replacement) = (&b"@@HOMEBREW_PREFIX@@"[..], &b"/opt/zerobrew"[..]);
        let mut i = 0;
        while i < data.len() {
            if data[i..].starts_with(needle) {
                out.extend_from_slice(replacement);
                i += needle.len();
            } else {
                out.push(data[i]);
                i += 1;
            }
        }
        out
    }

    fn signature_is_valid(data: &[u8]) -> bool {
        let trailer = data.len() - 8;
        let kind = u32::from_le_bytes(data[trailer..trailer + 4].try_into().unwrap());
        let hash_len = if kind == SHA256 { 32 } else { 64 };
        let body = &data[..trailer - hash_len];
        let hash = if kind == SHA256 {
            Sha256::digest(body).to_vec()
        } else {
            Sha512::digest(body).to_vec()
        };
        data[trailer - hash_len..trailer] == hash[..]
    }

    #[test]
    fn recomputes_sha512_signature_after_patching() {
        let edited = patched(&phar(BODY, SHA512));
        assert!(!signature_is_valid(&edited));

        let fixed = resign(&edited).expect("patched phar should be re-signed");
        assert!(signature_is_valid(&fixed));
        assert_eq!(fixed.len(), edited.len());
    }

    #[test]
    fn recomputes_sha256_signature_after_patching() {
        let fixed = resign(&patched(&phar(BODY, SHA256))).unwrap();
        assert!(signature_is_valid(&fixed));
    }

    #[test]
    fn leaves_valid_phars_alone() {
        assert_eq!(resign(&phar(BODY, SHA512)), None);
    }

    #[test]
    fn bottled_phar_keeps_member_offsets_and_updates_both_checksums() {
        fn archive(member: &[u8]) -> Vec<u8> {
            let filename = b"CaBundle.php";
            let mut manifest = 1u32.to_le_bytes().to_vec();
            manifest.extend_from_slice(&[17, 0]); // format version
            for value in [0, 0, 0, filename.len() as u32] {
                manifest.extend_from_slice(&value.to_le_bytes());
            }
            manifest.extend_from_slice(filename);
            let size = member.len() as u32;
            for value in [size, 0, size, crc(member), 0o644, 0] {
                manifest.extend_from_slice(&value.to_le_bytes());
            }
            let mut body = b"#!/usr/bin/env php\n<?php __HALT_COMPILER(); ?>\r\n".to_vec();
            body.extend_from_slice(&(manifest.len() as u32).to_le_bytes());
            body.extend(manifest);
            body.extend_from_slice(member);
            phar(&body, SHA512)
        }
        let original = archive(b"/opt/homebrew/etc/openssl/cert.pem");
        let bottled = replace_all(&original, b"/opt/homebrew", b"@@HOMEBREW_PREFIX@@").unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("composer");
        fs::write(&path, bottled).unwrap();
        relocate_bottled_phar(&path, "/opt/homebrew", "/opt/bru").unwrap();
        assert_eq!(
            fs::read(&path).unwrap(),
            archive(b"/opt/bru//////etc/openssl/cert.pem")
        );
    }

    #[test]
    fn leaves_unsupported_signature_types_alone() {
        let mut data = BODY.to_vec();
        data.extend_from_slice(&[0u8; 20]);
        data.extend_from_slice(&0x0002u32.to_le_bytes());
        data.extend_from_slice(MAGIC);
        assert_eq!(resign(&data), None);
    }

    #[test]
    fn ignores_files_that_are_not_phars() {
        assert_eq!(resign(b"#!/bin/sh\necho hello\n"), None);
        assert_eq!(resign(b"GBMB"), None);
        let mut not_phar = vec![b'x'; 100];
        not_phar.extend_from_slice(&SHA512.to_le_bytes());
        not_phar.extend_from_slice(MAGIC);
        assert_eq!(resign(&not_phar), None);
    }
}
