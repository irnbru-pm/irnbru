fn main() {
    if let Err(error) = bru::integrated::run() {
        if bru::integrated::offer_helper_setup(error.as_ref()) {
            eprintln!("irnbru: human approval required");
            eprintln!("bru: Complete privileged helper setup in IrnBru, then retry this command.");
        } else {
            eprintln!("bru: {error}");
        }
        std::process::exit(if bru::cancel::requested() {
            bru::cancel::exit_code()
        } else {
            1
        });
    }
    if bru::cancel::requested() {
        std::process::exit(bru::cancel::exit_code());
    }
}
