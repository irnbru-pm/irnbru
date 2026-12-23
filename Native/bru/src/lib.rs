pub mod cancel;
pub mod catalog;
pub(crate) use bru_types::{cargo_tool, go, rustup};
pub mod policy;
pub mod tap;
pub mod progress;

pub const PREFIX: &str = "/opt/bru";

mod version;

#[cfg(feature = "integrated")]
pub mod integrated;
#[cfg(feature = "integrated")]
mod uv;
#[cfg(feature = "integrated")]
mod mise;
#[cfg(feature = "integrated")]
pub mod preparation;

#[cfg(feature = "integrated")]
pub mod preparation_sandbox;

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
