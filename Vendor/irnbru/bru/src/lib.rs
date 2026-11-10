pub mod cancel;
pub mod catalog;
pub mod cli;
pub mod execute;
pub mod hooks;
pub mod identity;
pub mod locking;
pub mod manager;
pub mod policy;
pub mod progress;
pub mod sandbox;
pub mod services;
pub mod updates;
pub mod vault;

pub const PREFIX: &str = "/opt/bru";

mod version;

#[cfg(feature = "integrated")]
pub mod integrated;
#[cfg(feature = "integrated")]
pub mod preparation;

#[cfg(feature = "integrated")]
pub mod preparation_sandbox;
