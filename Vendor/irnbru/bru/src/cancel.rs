//! Signals request cancellation; cleanup and transaction boundaries stay in normal code.
use std::{
    future::Future,
    io,
    sync::atomic::{AtomicI32, Ordering},
    time::Duration,
};
static SIGNAL: AtomicI32 = AtomicI32::new(0);
extern "C" fn handle(signal: libc::c_int) {
    let _ = SIGNAL.compare_exchange(0, signal, Ordering::Relaxed, Ordering::Relaxed);
}
pub fn install() -> io::Result<()> {
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        let mut action: libc::sigaction = unsafe { std::mem::zeroed() };
        action.sa_sigaction = handle as *const () as usize;
        unsafe {
            libc::sigemptyset(&mut action.sa_mask);
            if libc::sigaction(signal, &action, std::ptr::null_mut()) != 0 {
                return Err(io::Error::last_os_error());
            }
        }
    }
    Ok(())
}
pub fn requested() -> bool {
    SIGNAL.load(Ordering::Relaxed) != 0
}
pub fn exit_code() -> i32 {
    128 + SIGNAL.load(Ordering::Relaxed)
}
pub fn check() -> io::Result<()> {
    if requested() {
        Err(io::Error::new(
            io::ErrorKind::Interrupted,
            "operation cancelled",
        ))
    } else {
        Ok(())
    }
}
pub async fn cancelled() {
    while !requested() {
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}
/// Only use around work that has no detached threads or subprocesses to join.
pub async fn until<F: Future>(future: F) -> io::Result<F::Output> {
    check()?;
    tokio::select! {
        biased;
        _ = cancelled() => Err(io::Error::new(io::ErrorKind::Interrupted, "operation cancelled")),
        result = future => Ok(result),
    }
}

/// Hooks run in their own group so cancellation reaches their descendants too.
pub fn output(command: &mut std::process::Command) -> io::Result<std::process::Output> {
    use std::{io::Read, os::unix::process::CommandExt, process::Stdio};
    check()?;
    let mut child = command
        .process_group(0)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let mut stdout = child.stdout.take().unwrap();
    let mut stderr = child.stderr.take().unwrap();
    std::thread::scope(|scope| {
        let out = scope.spawn(move || {
            let mut bytes = Vec::new();
            stdout.read_to_end(&mut bytes).map(|_| bytes)
        });
        let err = scope.spawn(move || {
            let mut bytes = Vec::new();
            stderr.read_to_end(&mut bytes).map(|_| bytes)
        });
        let status = loop {
            if requested() {
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                break child.wait();
            }
            match child.try_wait() {
                Ok(Some(status)) => break Ok(status),
                Ok(None) => std::thread::sleep(Duration::from_millis(25)),
                Err(error) => {
                    unsafe {
                        libc::kill(-(child.id() as i32), libc::SIGKILL);
                    }
                    let _ = child.wait();
                    break Err(error);
                }
            }
        };
        let stdout = out
            .join()
            .map_err(|_| io::Error::other("stdout reader panicked"))??;
        let stderr = err
            .join()
            .map_err(|_| io::Error::other("stderr reader panicked"))??;
        check()?;
        Ok(std::process::Output {
            status: status?,
            stdout,
            stderr,
        })
    })
}
