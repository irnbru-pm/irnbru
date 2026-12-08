/// Keep in sync with IRNBRU_MAX_BOTTLE_FILE_BYTES in the privileged installer.
pub const MAX_BOTTLE_FILE_BYTES: u64 = 1024 * 1024 * 1024;

pub(crate) mod bounded;
pub mod extract;
pub mod patch;

pub use extract::{
    Extracted, extract_archive, extract_archive_from_reader, extract_tarball,
    extract_tarball_from_reader, is_archive,
};
