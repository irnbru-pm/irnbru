pub mod cli;
pub mod commands;
pub mod init;
pub mod logging;
pub mod ui;
pub mod utils;

/// The inherited CLI is a reference implementation, not a privileged frontend.
pub fn refuse_privileged_execution() {
    #[cfg(unix)]
    unsafe {
        if libc::getuid() == 0
            || libc::geteuid() == 0
            || libc::getuid() != libc::geteuid()
            || libc::getgid() != libc::getegid()
        {
            eprintln!("error: inherited zerobrew commands must not run as root, setuid, or setgid");
            std::process::exit(1);
        }
    }
}
