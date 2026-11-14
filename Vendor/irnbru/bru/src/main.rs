fn main() {
    if let Err(error) = bru::integrated::run() {
        eprintln!("bru: {error}");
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
