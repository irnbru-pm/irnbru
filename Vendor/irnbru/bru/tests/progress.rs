//! Exercise the real terminal renderer in isolated processes: sanitization and
//! console's cached color policy must not leak between test cases.
use bru::progress::Progress;
use std::{
    fs::File,
    io::Read,
    os::fd::FromRawFd,
    process::{Command, Stdio},
    time::Duration,
};
use zb_io::progress::InstallProgress;

#[test]
fn presentation_child() {
    if std::env::var_os("BRU_PRESENTATION_CHILD").is_none() {
        return;
    }
    bru::progress::configure();
    bru::identity::sanitize_environment();
    let p = Progress::start("resolving package graph…");
    std::thread::sleep(Duration::from_millis(120));
    p.downloads(["a".into(), "queued".into()]);
    p.event(InstallProgress::DownloadProgress {
        name: "a".into(),
        downloaded: 512,
        total_bytes: Some(1024),
    });
    std::thread::sleep(Duration::from_millis(120));
    bru::progress::suspend(|| eprintln!("ALL SIZES KNOWN"));
    p.event(InstallProgress::DownloadStarted {
        name: "queued".into(),
        total_bytes: Some(0),
    });
    for downloaded in [0, 9, 99, 512, 999, 1024] {
        p.event(InstallProgress::DownloadProgress {
            name: "a".into(),
            downloaded,
            total_bytes: Some(1024),
        });
        std::thread::sleep(Duration::from_millis(60));
    }
    p.activating("a");
    std::thread::sleep(Duration::from_millis(120));
    bru::progress::suspend(|| eprintln!("APPROVAL NOTICE"));
    p.installed(std::path::Path::new("/opt/bru/pkg/a/1.2.3"));
    drop(p);
    eprintln!("COMMAND OUTPUT");
}

fn capture(mut command: Command, width: u16) -> String {
    let (mut master, mut slave) = (0, 0);
    let mut size = libc::winsize {
        ws_row: 24,
        ws_col: width,
        ws_xpixel: 0,
        ws_ypixel: 0,
    };
    assert_eq!(
        unsafe {
            libc::openpty(
                &mut master,
                &mut slave,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &mut size,
            )
        },
        0
    );
    let mut master = unsafe { File::from_raw_fd(master) };
    let slave = unsafe { File::from_raw_fd(slave) };
    command
        .env("TERM", "xterm-256color")
        .env_remove("CLICOLOR_FORCE")
        .stderr(Stdio::from(slave))
        .stdout(Stdio::null());
    let mut child = command.spawn().unwrap();
    drop(command);
    let mut bytes = Vec::new();
    let mut buf = [0; 4096];
    loop {
        match master.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => bytes.extend_from_slice(&buf[..n]),
            Err(e) if e.raw_os_error() == Some(libc::EIO) => break,
            Err(e) => panic!("reading terminal: {e}"),
        }
    }
    let _ = child.wait().unwrap();
    String::from_utf8(bytes).unwrap()
}

#[test]
fn terminal_phases_survive_sanitization_and_clear_before_command_output() {
    for width in [40, 80, 120, 200] {
        for no_color in [false, true] {
            let mut cmd = Command::new(std::env::current_exe().unwrap());
            cmd.args(["--exact", "presentation_child", "--nocapture"])
                .env("BRU_PRESENTATION_CHILD", "1")
                .env_remove("NO_COLOR");
            if no_color {
                cmd.env("NO_COLOR", "1");
            }
            let output = capture(cmd, width);
            assert!(output.contains("resolving package graph"), "{output:?}");
            assert!(
                output.contains('%'),
                "bar hidden after all sizes are known: {output:?}"
            );
            let before_total = output.split("ALL SIZES KNOWN").next().unwrap();
            assert!(
                !before_total.contains('%'),
                "partial total shown: {output:?}"
            );
            assert!(before_total.contains("downloaded"), "{output:?}");
            for frame in output.split('\r').filter(|frame| frame.contains('%')) {
                assert!(
                    console::strip_ansi_codes(frame).is_ascii(),
                    "download frames must not depend on terminal Unicode glyph widths: {frame:?}"
                );
                assert_eq!(
                    console::strip_ansi_codes(frame).len(),
                    usize::from(width),
                    "{frame:?}"
                );
            }
            assert!(output.contains("installing a"), "{output:?}");
            assert!(output.contains("/opt/bru/pkg/a/1.2.3"), "{output:?}");
            assert!(!output.split("downloading").next().unwrap().contains("B/s"));
            assert_eq!(output.contains("\x1b[31m"), !no_color, "{output:?}");
            let before_command = output.split("COMMAND OUTPUT").next().unwrap();
            assert!(
                before_command.ends_with("\x1b[2K"),
                "bar wasn't cleared: {output:?}"
            );
        }
    }
}

#[test]
fn cli_announces_resolution_before_catalog_validation() {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_bru"));
    cmd.args(["plan", "../invalid"]).env("NO_COLOR", "1");
    let output = capture(cmd, 80);
    let status = output.find("resolving package graph").expect(&output);
    let error = output.find("bru:").expect(&output);
    assert!(status < error, "{output:?}");
}

#[test]
fn redirected_output_has_plain_status_lines() {
    let output = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "presentation_child", "--nocapture"])
        .env("BRU_PRESENTATION_CHILD", "1")
        .env("TERM", "xterm-256color")
        .output()
        .unwrap();
    assert!(output.status.success());
    let output = String::from_utf8(output.stderr).unwrap();
    assert!(output.contains("resolving package graph…\n"), "{output:?}");
    assert!(output.contains("/opt/bru/pkg/a/1.2.3\n"), "{output:?}");
    assert!(!output.contains('\x1b'), "{output:?}");
}
