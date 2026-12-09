"""Build pure Python distributions inside the offline formula sandbox."""
import importlib
import importlib.metadata
import json
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import tomllib

TOOLS = Path(__file__).resolve().parent / "tools"
sys.path.insert(0, str(TOOLS))
from installer import install
from installer.destinations import SchemeDictionaryDestination
from installer.sources import WheelFile
from packaging.requirements import Requirement


def requirements_available(requirements):
    for value in requirements:
        req = Requirement(value)
        if req.marker and not req.marker.evaluate():
            continue
        if req.url or importlib.metadata.version(req.name) not in req.specifier:
            raise ValueError(f"unavailable offline build requirement: {value}")


def unpack(source, directory):
    total = 0
    with tarfile.open(source, "r:gz") as archive:
        for index, member in enumerate(archive):
            total += member.size
            if (index >= 1_000_000 or total > 128 << 30 or len(member.name) > 1024
                    or not (member.isfile() or member.isdir())
                    or member.name.startswith("/") or ".." in Path(member.name).parts):
                raise ValueError("unsupported Python source archive member")
            archive.extract(member, directory, filter="data")
    roots = list(directory.iterdir())
    if len(roots) != 1 or not roots[0].is_dir():
        raise ValueError("expected a single source distribution root")
    return roots[0]


def build_one(source, output):
    os.chdir(source)
    config = tomllib.loads(Path("pyproject.toml").read_text()) if Path("pyproject.toml").exists() else {}
    system = config.get("build-system", {"requires": ["setuptools"], "build-backend": "setuptools.build_meta:__legacy__"})
    requirements_available(system["requires"])
    for path in reversed(system.get("backend-path", [])):
        resolved = (source / path).resolve()
        if not resolved.is_relative_to(source):
            raise ValueError("invalid local backend path")
        sys.path.insert(0, str(resolved))
    module, _, attr = system.get("build-backend", "setuptools.build_meta:__legacy__").partition(":")
    backend = importlib.import_module(module)
    for part in attr.split(".") if attr else ():
        backend = getattr(backend, part)
    if hasattr(backend, "get_requires_for_build_wheel"):
        requirements_available(backend.get_requires_for_build_wheel())
    wheel = backend.build_wheel(str(output))
    if Path(wheel).name != wheel or not wheel.endswith("-none-any.whl"):
        raise ValueError("expected a pure Python wheel")
    return output / wheel


def main(job, store, count, index):
    scratch = job / "python-work"
    keg = job / "keg"
    stable = Path("/opt/bru/opt") / store / "libexec"
    version = f"{sys.version_info.major}.{sys.version_info.minor}"
    runtime = Path("/opt/bru/opt") / f"python@{version}" / "bin"
    venv = keg / "libexec"
    scripts = venv / "bin"
    with (job / "requests/python-options").open("rb") as file:
        options = json.loads(file.read(4097))
    selected = options["selected"]
    if not isinstance(selected, list) or len(selected) > count or not all(type(i) is int and 0 <= i < count for i in selected):
        raise ValueError("invalid virtualenv resource selection")
    if index == 0:
        scripts.mkdir(parents=True)
        (venv / "pyvenv.cfg").write_text(f"home = {runtime}\ninclude-system-site-packages = {str(options['system_site_packages']).lower()}\nversion = {version}\n")
        for name in ("python", "python3", f"python{version}"):
            (scripts / name).symlink_to(runtime / f"python{version}")
    os.environ["TMPDIR"] = str(scratch)
    with tempfile.TemporaryDirectory(dir=scratch) as folder:
        work = Path(folder)
        if index < len(selected):
            source = unpack(job / "python-inputs" / str(selected[index]), work)
        else:
            source = work / "source"
            shutil.copytree(job / "archive", source, symlinks=True)
        wheels = work / "wheels"
        wheels.mkdir()
        wheel = build_one(source, wheels)
        site = str(venv / f"lib/python{version}/site-packages")
        dest = SchemeDictionaryDestination(
            {"purelib": site, "platlib": site, "scripts": str(scripts), "data": str(venv),
             "headers": str(venv / "include")}, str(stable / "bin/python"), "posix", bytecode_optimization_levels=())
        before = set(scripts.iterdir())
        with WheelFile.open(wheel) as distribution:
            distribution.validate_record()
            install(distribution, dest, {"INSTALLER": b"pip\n"})
        if index == len(selected):
            if options["link_manpages"] and any((venv / "share/man").glob("man*/*")):
                raise ValueError("virtualenv manpage publication requires review")
            (keg / "bin").mkdir(exist_ok=True)
            for script in set(scripts.iterdir()) - before:
                (keg / "bin" / script.name).symlink_to(Path("../libexec/bin") / script.name)
    if index < len(selected):
        # Reinitialize Python between build backends under the same Seatbelt profile.
        os.execv(sys.executable, [sys.executable, "-IBS", __file__, str(job), store, str(count), str(index + 1)])


if __name__ == "__main__":
    job, store = sys.argv[1:3]
    if len(sys.argv) == 5:
        count, index = int(sys.argv[3]), int(sys.argv[4])
    else:
        request = json.load(sys.stdin)
        count, index, store = request["count"], 0, request["store"]
    main(Path(job), store, count, index)
