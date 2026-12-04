#!/usr/bin/env python3
"""Compare a prepared single-executable release with Homebrew in a disposable, disconnected macOS VM.

The base image needs Tart Guest Agent, Homebrew and passwordless sudo for the
guest admin. The guest runs the pinned install as nobody. Only stdin and stdout
cross the VM boundary. No live prefix or guest base image is modified.
"""
import argparse
import hashlib
import json
from pathlib import Path
import socket
import subprocess
import tempfile
import tarfile
import time
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[2]
TART = "/opt/bru/bin/tart"
ORACLE = r"""
require "formulary"
require "cleaner"
require "extend/pathname/write_mkpath_extension"
Pathname.activate_extensions!
require "digest"
require "json"
request = JSON.parse(STDIN.read)
work = Pathname(ENV.fetch("HOME")).realpath
pin = request.fetch("pin")
raw = Pathname(request.fetch("raw"))
raise "wrong release" unless raw.size == pin.fetch("size") && Digest::SHA256.file(raw).hexdigest == pin.fetch("sha256")
source = request.fetch("source")
raise "wrong formula" unless Digest::SHA256.hexdigest(source) == pin.fetch("formula_sha256")
name = pin.fetch("qualified").split("/").last
owner, tap_name, = pin.fetch("qualified").split("/")
formula = Formulary.from_contents(name, work/"#{name}.rb", source, tap: Tap.fetch(owner, tap_name))
stage = work/"archive"
stage.mkpath
if pin["using"] == "nounzip"
  FileUtils.cp(raw, stage/pin.fetch("archive_members").fetch(0))
else
  member = pin.fetch("files").fetch(0).fetch("member")
  target = stage/member
  command = request.fetch("format") == "zip" ? ["/usr/bin/unzip", "-p", raw.to_s, member] :
    ["/usr/bin/tar", "-xOf", raw.to_s, "--", member]
  IO.popen(command) do |reader|
    File.open(target, "wb", 0755) { |out| IO.copy_stream(reader, out) }
  end
  raise "wrong executable" unless $?.success? && Digest::SHA256.file(target).hexdigest == pin.fetch("files").first.fetch("digest")
end
formula.define_singleton_method(:prefix) { work/"keg" }
formula.define_singleton_method(:buildpath) { stage }
Dir.chdir(stage) { formula.install }
Cleaner.new(formula).clean
files = (work/"keg").glob("**/*").reject(&:directory?).to_h do |path|
  raise "unexpected symlink" if path.symlink?
  [path.relative_path_from(work/"keg").to_s, [Digest::SHA256.file(path).hexdigest, path.executable?]]
end
puts JSON.generate(files)
"""


def guest(vm, *args, **opts):
    return subprocess.check_output([TART, "exec", vm, *map(str, args)], timeout=90, **opts)


def compare(vm, prepared, name, release, capture):
    pins = json.loads((ROOT/"Sources/IrnBruInstallation/PopularArchives.json").read_bytes())
    pin = pins[name]
    keg = prepared/"pkg"/pin["store"]/pin["version"] if prepared else None
    archive_format = "raw"
    if pin.get("using") == "nounzip":
        raw = release or keg/pin["files"][0]["to"]
    else:
        if not release or len(pin["files"]) != 1:
            raise ValueError("supply the pinned single-executable archive with --release")
        raw = release
        archive_format = "zip" if zipfile.is_zipfile(raw) else "tar"
        if archive_format == "zip":
            with zipfile.ZipFile(raw) as archive:
                member, = archive.infolist()
                filename, mode = member.filename, member.external_attr >> 16
        else:
            with tarfile.open(raw) as archive:
                member, = archive.getmembers()
                if not member.isfile():
                    raise ValueError("expected a regular archive member")
                filename, mode = member.name, member.mode
        if filename != pin["files"][0]["member"] or "/" in filename or not mode & 0o111:
            raise ValueError("unexpected archive executable")
    with raw.open("rb") as stream:
        if raw.stat().st_size != pin["size"] or hashlib.file_digest(stream, "sha256").hexdigest() != pin["sha256"]:
            raise ValueError("release differs from the pinned digest")
    scratch = guest(vm, "/usr/bin/mktemp", "-d", "/private/tmp/irnbru.XXXXXXXX").decode().strip()
    guest(vm, "/bin/chmod", "755", scratch)
    with raw.open("rb") as stream:
        subprocess.run([TART, "exec", "-i", vm, "/bin/sh", "-c",
                        'cat > "$1/release" && chmod 444 "$1/release"', "sh", scratch],
                       stdin=stream, timeout=180, check=True)
    home = guest(vm, "/usr/bin/sudo", "-nu", "nobody", "/usr/bin/mktemp", "-d",
                 "/private/tmp/irnbru-build.XXXXXXXX").decode().strip()
    source = (ROOT/"Native/bru/src/tap/popular"/(name + ".rb")).read_text()
    request = json.dumps(dict(pin=pin, source=source, format=archive_format, raw=scratch + "/release")).encode()
    result = subprocess.check_output([TART, "exec", "-i", vm, "/bin/sh", "-c",
        'cd /private/tmp && exec "$@"', "sh", "/usr/bin/sudo", "-nu", "nobody", "/usr/bin/env", "-i",
        "HOME=" + home, "TMPDIR=" + home, "PATH=/opt/homebrew/bin:/usr/bin:/bin",
        "HOMEBREW_NO_INSTALL_FROM_API=1", "HOMEBREW_NO_AUTO_UPDATE=1", "HOMEBREW_NO_ANALYTICS=1", "HOMEBREW_DEVELOPER=1",
        "HOMEBREW_CACHE=" + home + "/cache", "HOMEBREW_LOGS=" + home + "/logs",
        "/opt/homebrew/bin/brew", "ruby", "-e", ORACLE], input=request, timeout=180)
    expected = json.loads(result.splitlines()[-1])
    if capture:
        capture.mkdir(parents=True, exist_ok=True)
        outputs = {op["to"] for op in pin["operations"] if "run" in op}
        for shell, relative in [("bash", f"etc/bash_completion.d/{name}"), ("zsh", f"share/zsh/site-functions/_{name}"),
                                ("fish", f"share/fish/vendor_completions.d/{name}.fish")]:
            if relative in outputs:
                data = guest(vm, "/usr/bin/sudo", "-nu", "nobody", "/usr/bin/head", "-c", str((8 << 20) + 1),
                             home + "/keg/" + relative)
                if not 0 < len(data) <= 8 << 20 or [hashlib.sha256(data).hexdigest(), False] != expected[relative]:
                    raise ValueError(f"unexpected guest completion {relative}")
                (capture / f"{name}.{shell}").write_bytes(data)
        print(f"{name} {pin['version']}: captured Homebrew completion files in {capture}")
    if not keg:
        return
    actual = {}
    for path in keg.rglob("*"):
        if path.is_dir():
            continue
        if path.is_symlink():
            raise ValueError(f"unexpected prepared link {path}")
        with path.open("rb") as stream:
            actual[str(path.relative_to(keg))] = [hashlib.file_digest(stream, "sha256").hexdigest(),
                                                 bool(path.stat().st_mode & 0o111)]
    if actual != expected:
        raise ValueError(f"Homebrew files or permissions differ for {name}")
    print(f"{name} {pin['version']}: all {len(actual)} files match Homebrew")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vm-base", required=True)
    parser.add_argument("--release", type=Path, help="pinned raw binary or single-executable archive")
    parser.add_argument("--capture-completions", type=Path, help="copy reviewed Homebrew output paths to this directory")
    parser.add_argument("prepared", nargs="?", type=Path)
    parser.add_argument("name")
    args = parser.parse_args()
    if not args.prepared and not (args.release and args.capture_completions):
        parser.error("provide prepared outputs, or a release and completion capture directory")
    vm = "irnbru-formula-test-" + uuid.uuid4().hex
    subprocess.run([TART, "clone", args.vm_base, vm], check=True)
    try:
        nic, sink = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
        with nic, sink, tempfile.TemporaryFile() as log:
            # The other endpoint has no forwarding path to the host or Internet.
            proc = subprocess.Popen([TART, "run", vm, "--no-graphics", "--no-audio", "--no-clipboard",
                                     "--no-usb-accessories", "--net-fd", str(nic.fileno())],
                                    pass_fds=(nic.fileno(),), stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + 180
                while proc.poll() is None and time.monotonic() < deadline:
                    try:
                        guest(vm, "/usr/bin/true", stderr=subprocess.DEVNULL)
                        break
                    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                        time.sleep(1)
                else:
                    raise RuntimeError("disconnected guest did not become ready")
                compare(vm, args.prepared, args.name, args.release, args.capture_completions)
            finally:
                if proc.poll() is None:
                    subprocess.run([TART, "stop", vm], check=True, timeout=60)
                proc.wait(timeout=60)
    finally:
        subprocess.run([TART, "delete", vm], check=True)


if __name__ == "__main__":
    main()
