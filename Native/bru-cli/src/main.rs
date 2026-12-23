mod cli;
mod doctor;
mod integrated;
use bru_types::{Result, cargo_tool, component, go, hash, rustup, uv};
const PREFIX: &str = "/opt/bru";

fn main() {
    if let Err(error) = integrated::run() {
        if integrated::offer_helper_setup(error.as_ref()) {
            eprintln!("irnbru: human approval required");
            eprintln!("bru: Complete privileged helper setup in IrnBru, then retry this command.");
        } else {
            eprintln!("bru: {error}");
        }
        std::process::exit(1);
    }
}
