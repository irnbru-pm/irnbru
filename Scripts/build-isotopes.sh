#!/bin/bash
# --- irnbru
# capabilities:
#   gh: write
#   gpg-signing: local-write
#   git-ssh: write
# ---
# Adapted from av.tap/scripts/build-isotopes.sh: discover, hand off, resume.
set -euo pipefail
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
  cat <<'HELP'
Usage: Scripts/build-isotopes.sh --all [--dry-run] [--clone-root PATH]
       Scripts/build-isotopes.sh [--dry-run] [--clone-root PATH] [--revision N]
       Scripts/build-isotopes.sh --continue --tag vX.Y.Z --commit SHA [--revision N]

Select --tool gh (default), cf, flyctl, az, doctl, vercel, firebase, hog, supabase, railway or keyring. Daily discovery prepares an upstream merge and exits 75 for review.
Resume with the exact reviewed commit to test, build, sign and publish.
Existing releases are verified; published assets and tags are never replaced.
--dry-run reads GitHub metadata without cloning, building or publishing.
Run from the IrnBru checkout. No Homebrew tap or formula is involved.
HELP
  exit 0
fi
if [[ -z "${AV_RUN:-}" ]]; then
  exec bru run "$0" "$@"
fi
# Keep the registered shell alive so descendants retain the verified script chain.
/usr/bin/python3 - "$@" <<'PY'
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shlex
import shutil
import subprocess
import tarfile
import sys
import tempfile

# The blessed script owns the publication destinations and signing identities.
TOOLS = {
    "gh": ("irnbru-pm/gh-cli", "cli/cli", "gh-darwin-arm64", "manifest.json", "dev.mxcl.irnbru.gh", "dev.mxcl.irnbru.approval"),
    "cf": ("irnbru-pm/cf", "cloudflare/cf", "cf-darwin-arm64.tar.gz", "cf-release.json", "dev.mxcl.irnbru.cf", "dev.mxcl.irnbru.cf-approval"),
    "az": ("irnbru-pm/azure-cli", "Azure/azure-cli", "az-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.az", "dev.mxcl.irnbru.az-approval"),
    "vercel": ("irnbru-pm/vercel", "vercel/vercel", "vercel-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.vercel", "dev.mxcl.irnbru.vercel-approval"),
    "firebase": ("irnbru-pm/firebase-tools", "firebase/firebase-tools", "firebase-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.firebase", "dev.mxcl.irnbru.firebase-approval"),
    "hog": ("irnbru-pm/hog", "PostHog/hog", "hog-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.hog", "dev.mxcl.irnbru.hog-approval"),
    "supabase": ("irnbru-pm/supabase-cli", "supabase/cli", "supabase-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.supabase", "dev.mxcl.irnbru.supabase-approval"),
    "keyring": ("irnbru-pm/keyring", "jaraco/keyring", "keyring-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.keyring", "dev.mxcl.irnbru.keyring-approval"),
    "railway": ("irnbru-pm/railway-cli", "railwayapp/cli", "railway-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.railway", "dev.mxcl.irnbru.railway-approval"),
    "doctl": ("irnbru-pm/doctl", "digitalocean/doctl", "doctl-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.doctl", "dev.mxcl.irnbru.doctl-approval"),
    "flyctl": ("irnbru-pm/flyctl", "superfly/flyctl", "fly-darwin-arm64.tar.gz", "manifest.json", "dev.mxcl.irnbru.fly", "dev.mxcl.irnbru.fly-approval"),
}
BRANCH = "irnbru"
TEAM = "ZU76A67LGU"
IDENTITY = "Developer ID Application: Max Howell (ZU76A67LGU)"

def select_tool(tool):
    global PACKAGE, FORK, UPSTREAM, ARTIFACT, MANIFEST, IDENTIFIER, SERVICE
    PACKAGE = tool
    FORK, UPSTREAM, ARTIFACT, MANIFEST, IDENTIFIER, SERVICE = TOOLS[tool]

select_tool("gh")

def daily_revision(version_tag):
    tool = "fly" if PACKAGE == "flyctl" else PACKAGE
    version = json.loads((Path("Isotopes") / tool / "release.json").read_text())["release"]
    pattern = re.compile(re.escape(version_tag) + r"(?:\+bru|-irnbru)\.([1-9][0-9]*)")
    pinned = pattern.fullmatch(version)
    revision = int(pinned[1]) if pinned else 1
    page = 1
    while True:
        releases = api(f"repos/{FORK}/releases?per_page=100&page={page}")
        if not isinstance(releases, list):
            raise RuntimeError("Cannot establish existing fork revisions.")
        for release in releases:
            match = pattern.fullmatch(release["tag_name"])
            if match:
                revision = max(revision, int(match[1]))
        if len(releases) < 100:
            return revision
        page += 1

def run(*args, cwd=None, env=None, check=True):
    result = subprocess.run(args, cwd=cwd, env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and result.returncode:
        raise RuntimeError(f"{args[0]} failed ({result.returncode}): {result.stderr[-4000:]}")
    return result

def git(*args):
    return run("git", *args, cwd=source).stdout.strip()

def build_cache(volume=Path("/Volumes/Tundra")):
    if not volume.is_mount():
        if platform.node().split(".")[0].lower() == "pangolin":
            raise RuntimeError(f"Mount {volume} before building Isotopes on Pangolin.")
        return None
    cache = volume / "Library/Caches/IrnBru/Isotopes"
    cache.mkdir(parents=True, exist_ok=True)
    return cache

def build_environment(cache):
    env = os.environ.copy()
    if cache is None:
        return env
    for variable, directory in {
        "TMPDIR": "tmp", "XDG_CACHE_HOME": "xdg",
        "GOCACHE": "go-build", "GOMODCACHE": "go-mod", "GOTMPDIR": "tmp",
        "GOLANGCI_LINT_CACHE": "golangci-lint", "CARGO_HOME": "cargo",
        "CLANG_MODULE_CACHE_PATH": "clang", "SWIFTPM_MODULECACHE_OVERRIDE": "swift",
        "PIP_CACHE_DIR": "pip", "UV_CACHE_DIR": "uv",
        "npm_config_cache": "npm", "pnpm_config_cache_dir": "pnpm",
        "pnpm_config_store_dir": "pnpm-store",
        "YARN_CACHE_FOLDER": "yarn", "BUN_INSTALL_CACHE_DIR": "bun",
    }.items():
        path = cache / directory
        path.mkdir(exist_ok=True)
        env[variable] = str(path)
    return env

def prepare_build_tree(work, commit):
    tree = work / "source"
    # Cloudflare's build locates the repo root, and Vercel's install runs Husky.
    if PACKAGE in ("cf", "vercel"):
        # Let Git fall back to copies when the build is on another volume.
        run("git", "clone", "--no-checkout", str(source), str(tree))
        run("git", "checkout", "--detach", commit, cwd=tree)
    else:
        archive = work / "source.tar"
        run("git", "archive", "--format=tar", "--output", str(archive), commit, cwd=source)
        tree.mkdir()
        run("/usr/bin/tar", "-xf", str(archive), "-C", str(tree))
    return tree

def api(endpoint):
    result = run("gh", "api", endpoint, check=False)
    if result.returncode:
        # An auth/network/server failure is not evidence that a release is absent.
        if "HTTP 404" in result.stderr:
            return None
        raise RuntimeError(result.stderr)
    return json.loads(result.stdout)

def release_state(previous_tag=None):
    published = api(f"repos/{FORK}/releases/tags/{release_tag}")
    if published:
        if published["tag_name"] != release_tag:
            raise RuntimeError("Unexpected release tag.")
        return published
    # REST's tag lookup excludes drafts; authenticated listing includes them.
    page = 1
    while True:
        releases = api(f"repos/{FORK}/releases?per_page=100&page={page}")
        if releases is None:
            raise RuntimeError("Cannot list releases; absence is not established.")
        matches = [item for item in releases if item["tag_name"] in (release_tag, previous_tag)]
        if len(matches) > 1:
            raise RuntimeError("Multiple releases use this revision; review required.")
        if matches:
            return matches[0]
        if len(releases) < 100:
            return None
        page += 1

def clean():
    if git("status", "--porcelain", "--untracked-files=all"):
        raise RuntimeError("Source has local changes. Preserve or commit them; no cleanup was performed.")
    for name in ("rebase-apply", "rebase-merge", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD"):
        if Path(git("rev-parse", "--path-format=absolute", "--git-path", name)).exists():
            raise RuntimeError("Finish the pending Git operation before continuing.")

def digest(path):
    with path.open("rb") as stream:
        h = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def verify_code(path, identifier, expected_entitlements=None):
    rule = (f'anchor apple generic and certificate leaf[subject.OU] = "{TEAM}" '
            f'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
            f'and identifier "{identifier}"')
    run("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", "-R", "=" + rule, str(path))
    info = run("/usr/bin/codesign", "-d", "--verbose=4", str(path)).stderr
    flags = re.search(r"flags=0x([0-9a-fA-F]+)", info)
    if not flags or not int(flags[1], 16) & 0x10000:
        raise RuntimeError("Artifact lacks Hardened Runtime.")
    entitlements = run("/usr/bin/codesign", "-d", "--entitlements", ":-", str(path)).stdout.strip()
    if (plistlib.loads(entitlements.encode()) if entitlements else {}) != (expected_entitlements or {}):
        raise RuntimeError("Artifact has unexpected entitlements.")
    if run("/usr/bin/lipo", "-archs", str(path)).stdout.strip() != "arm64":
        raise RuntimeError("Expected only arm64.")
def verify_binary(path):
    if PACKAGE in ("flyctl", "cf", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"):
        return verify_bundle(path)
    verify_code(path, IDENTIFIER)
    # Exercise the exact signed bytes, without credentials or network.
    version = run(str(path), "--version").stdout
    if release_tag not in version:
        raise RuntimeError("Artifact version does not match its release.")

def verify_bundle(path):
    cf = PACKAGE == "cf"
    executable = "fly" if PACKAGE == "flyctl" else PACKAGE
    bundle_name = executable.capitalize() + ".app"
    # Downloaded archives are untrusted until their signed contents are verified.
    with tempfile.TemporaryDirectory() as temp, tarfile.open(path, "r:gz") as archive:
        root = Path(temp)
        for entry in archive:
            parts = entry.name.split("/")
            if parts[0] != bundle_name or any(p in ("", ".", "..") for p in parts):
                raise ValueError(f"Unexpected {PACKAGE} archive path")
            target = root.joinpath(*parts)
            if entry.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif entry.isfile():
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(entry) as src, target.open("xb") as out:
                    shutil.copyfileobj(src, out)
                target.chmod(0o755 if entry.mode & 0o111 else 0o644)
            else:
                raise ValueError(f"Unexpected {PACKAGE} archive member type")
        bundle = root / bundle_name
        launcher = bundle / "Contents/MacOS" / executable
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle))
        verify_code(launcher, IDENTIFIER)
        if PACKAGE in ("az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"):
            verify_code(bundle / "Contents/Helpers/worker", IDENTIFIER + ".worker",
                        {"com.apple.security.cs.allow-jit": True} if PACKAGE in ("vercel", "firebase", "hog", "supabase") else None)
            if PACKAGE == "hog":
                verify_code(bundle / "Contents/Helpers/hog-worker", IDENTIFIER + ".symbols")
            with (bundle / "Contents/Info.plist").open("rb") as stream:
                if plistlib.load(stream).get("CFBundleShortVersionString") != release_tag[1:]:
                    raise RuntimeError("Signed bundle version differs from release")
            return code_hash(bundle)
        if cf:
            verify_code(bundle / "Contents/Helpers/node", IDENTIFIER + ".node", {"com.apple.security.cs.allow-jit": True})
        else:
            verify_code(bundle / "Contents/Helpers/fly-worker", IDENTIFIER + ".worker")
        version = run(str(launcher), "--version").stdout.strip().split()
        # Older flyctl builds render their prerelease revision with a hyphen.
        expected = release_tag[1:] if cf else release_tag[1:].replace("-irnbru.", "-irnbru-")
        if not version or version[-1] != expected:
            raise RuntimeError(f"{PACKAGE} version differs from reviewed release")
        if cf:
            return code_hash(bundle)

def code_hash(bundle):
    info = run("/usr/bin/codesign", "-dvvv", str(bundle)).stderr
    match = re.search(r"^CDHash=([0-9a-f]{40})$", info, re.M)
    if not match:
        raise RuntimeError("Missing signed bundle code hash.")
    return match[1]

def prerelease():
    return PACKAGE == "cf" and "-" in tag

def verify_pair(directory, expected_source=None):
    metadata = json.loads((directory / MANIFEST).read_text())
    expected = {"schema": 1, "package": PACKAGE, "repository": FORK,
                "upstream_repository": UPSTREAM, "upstream_tag": tag,
                "upstream_commit": upstream_sha, "release": release_tag,
                "revision": args.revision, "artifact": ARTIFACT,
                "identifier": IDENTIFIER, "team": TEAM,
                "architecture": "arm64", "minimum_macos": "27.0",
                "approval_service": SERVICE}
    if any(metadata.get(k) != v for k, v in expected.items()):
        raise RuntimeError("Release manifest identity or provenance mismatch.")
    if not re.fullmatch("[0-9a-f]{64}" if PACKAGE == "hog" else "[0-9a-f]{40}", metadata.get("source_commit", "")):
        raise RuntimeError("Invalid source commit.")
    if expected_source and metadata["source_commit"] != expected_source:
        raise RuntimeError("Release does not match the reviewed source commit.")
    binary = directory / ARTIFACT
    if metadata.get("sha256") != digest(binary) or metadata.get("size") != binary.stat().st_size:
        raise RuntimeError("Release artifact digest/size mismatch.")
    cdhash = verify_binary(binary)
    if PACKAGE in ("cf", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring") and cdhash != metadata.get("cdhash"):
        raise RuntimeError("Signed bundle code hash differs from the manifest.")
    return metadata

def verify_remote(release, expected_source=None):
    if release["prerelease"] != prerelease() or release["tag_name"] != release_tag:
        raise RuntimeError("Unexpected release metadata.")
    names = [asset["name"] for asset in release["assets"]]
    if sorted(names) != sorted([ARTIFACT, MANIFEST]):
        raise RuntimeError("Release assets are incomplete or unexpected.")
    with tempfile.TemporaryDirectory(prefix="irnbru-release-check-") as temporary:
        directory = Path(temporary)
        run("gh", "release", "download", release_tag, "--repo", FORK, "--dir", str(directory))
        # GitHub assets do not retain POSIX mode bits.
        (directory / ARTIFACT).chmod(0o500)
        metadata = verify_pair(directory, expected_source)
    refs = run("git", "ls-remote", f"https://github.com/{FORK}.git",
               f"refs/tags/{release_tag}").stdout.split()
    if not refs or refs[0] != metadata["source_commit"]:
        raise RuntimeError("Release tag differs from the manifest source.")
    return metadata

def prepare_version_parser(tree):
    # Make changes in the checkout before review, never in the signed build tree.
    script = tree / "isotope/build.py"
    if script.is_file() and not script.is_symlink() and not script.parent.is_symlink():
        original = script.read_text()
        updated = re.sub(r"\bversion\.split\('(?:-irnbru\.|-)'\)\[0\]", "version.split('+')[0]", original)
        if updated != original:
            script.write_text(updated)

def handoff():
    if args.all:
        with tempfile.NamedTemporaryFile(mode="w", dir=root, delete=False) as f:
            json.dump({"tool": PACKAGE, "tag": tag, "revision": args.revision, "upstream": upstream_sha}, f)
        Path(f.name).replace(root / "pending-review.json")
    print(f"""CONTROLLING AGENT ACTION REQUIRED
Checkout: {source}
Upstream: {UPSTREAM} {tag} ({upstream_sha})
Release: {release_tag}

Review the upstream delta and the Isotope changes for {PACKAGE}.
Check version parsing and embedded versions against {release_tag[1:]}.
For Fly and Cloudflare check the version output, bundle fields and tests.
Resolve any merge, preserve credential routing and helper identity, run tests,
and commit all intentional changes. Do not use the stock CLI as a fallback.
Then run from the IrnBru checkout:
  Scripts/build-isotopes.sh --tool {PACKAGE} --continue --tag {tag} --revision {args.revision} --commit REVIEWED_SHA --clone-root {shlex.quote(str(root))}
""")
    raise SystemExit(75)

def publish(output):
    clean()
    if git("rev-parse", "HEAD") != args.commit:
        raise RuntimeError("Source changed while building.")
    if PACKAGE in ("firebase", "railway", "hog", "supabase", "vercel"):
        checks = run(sys.executable, "Tests/Integration/test-cloud-workers.py", output / ARTIFACT)
        print(checks.stdout, end="", flush=True)
    # Exact source and distinct lightweight tag; never force either ref.
    destination = f"git@github.com:{FORK}.git"
    run("git", "push", "--atomic", destination,
        f"{args.commit}:refs/heads/{BRANCH}",
        f"{args.commit}:refs/tags/{release_tag}", cwd=source)
    if not existing:
        run("gh", "release", "create", release_tag, "--repo", FORK, "--verify-tag", "--draft",
            *(["--prerelease"] if prerelease() else []),
            "--title", release_tag, "--notes", f"IrnBru {PACKAGE} Isotope from {UPSTREAM} {tag}, source {args.commit}.")
    current = release_state()
    if not current or not current["draft"]:
        raise RuntimeError("Expected the draft release before uploading.")
    for asset in current["assets"]:
        if asset["name"] not in (ARTIFACT, MANIFEST):
            raise RuntimeError("Unexpected draft asset; refusing to modify it.")
        with tempfile.TemporaryDirectory() as temporary:
            run("gh", "release", "download", release_tag, "--repo", FORK,
                "--pattern", asset["name"], "--dir", temporary)
            if digest(Path(temporary) / asset["name"]) != digest(output / asset["name"]):
                raise RuntimeError("Existing draft asset differs; no asset was replaced.")
    names = {asset["name"] for asset in current["assets"]}
    for name in (ARTIFACT, MANIFEST):
        if name not in names:
            run("gh", "release", "upload", release_tag, str(output / name), "--repo", FORK)
    verify_remote(release_state(), args.commit)
    run("gh", "release", "edit", release_tag, "--repo", FORK, "--draft=false")
    final = release_state()
    if not final or final["draft"]:
        raise RuntimeError("Release is still a draft; retry continuation.")
    verify_remote(final, args.commit)
    print(f"Published and verified https://github.com/{FORK}/releases/tag/{release_tag}")

parser = argparse.ArgumentParser(add_help=False)
selection = parser.add_mutually_exclusive_group()
selection.add_argument("--tool", choices=TOOLS)
selection.add_argument("--all", action="store_true")
parser.add_argument("--dry-run", action="store_true")
parser.add_argument("--continue", dest="resume", action="store_true")
parser.add_argument("--tag")
parser.add_argument("--commit")
parser.add_argument("--revision", type=int)
parser.add_argument("--clone-root", type=Path, default=Path("Build/isotope-maintenance"))
args = parser.parse_args()
if args.all and (args.resume or args.revision is not None):
    parser.error("--all selects revisions during discovery; resume an individual tool")
if args.revision is None:
    args.revision = 1
if args.revision < 1 or (args.resume and (not args.tag or not args.commit)):
    parser.error("--continue requires --tag and --commit; revision must be positive")
if not args.resume and (args.tag or args.commit):
    parser.error("--tag and --commit require --continue")
if args.commit and not re.fullmatch("[0-9a-f]{64}" if args.tool == "hog" else "[0-9a-f]{40}", args.commit):
    parser.error("--commit must be a full commit SHA")

def maintain(pending=None):
    global tag, upstream_sha, release_tag, existing, source
    requested = pending["tag"] if pending else args.tag
    if PACKAGE == "vercel":
        if requested:
            tag = requested
        else:
            refs = run("git", "ls-remote", "--refs", "--tags", f"https://github.com/{UPSTREAM}.git",
                       "refs/tags/vercel@*").stdout
            versions = re.findall(r"refs/tags/vercel@(\d+\.\d+\.\d+)$", refs, re.M)
            tag = "vercel@" + max(versions, key=lambda v: tuple(map(int, v.split("."))))
    else:
        upstream_release = api(f"repos/{UPSTREAM}/releases/" +
                               (f"tags/{requested}" if requested else "latest"))
        if not upstream_release or upstream_release["draft"] or (upstream_release["prerelease"] and PACKAGE != "cf"):
            raise RuntimeError("No stable upstream release found.")
        tag = upstream_release["tag_name"]
    version_pattern = r"[0-9]+\.[0-9]+\.[0-9]+"
    if PACKAGE == "cf":
        version_pattern = "cf@" + version_pattern + r"(?:-(?:rc|beta|alpha)\.[0-9]+)?"
    elif PACKAGE == "vercel":
        version_pattern = "vercel@" + version_pattern
    elif PACKAGE == "az":
        version_pattern = "azure-cli-" + version_pattern
    else:
        version_pattern = "v" + version_pattern
    if not re.fullmatch(version_pattern, tag):
        raise RuntimeError("Unexpected upstream tag; review required.")
    version_tag = "v" + tag[3:] if PACKAGE == "cf" else ("v" + tag[len("azure-cli-"):] if PACKAGE == "az" else tag)
    if PACKAGE == "vercel": version_tag = "v" + tag.removeprefix("vercel@")
    if pending:
        args.revision = pending["revision"]
    elif args.all:
        args.revision = daily_revision(version_tag)
    release_tag = f"{version_tag}+bru.{args.revision}"
    # Reuse the exact published or draft tag, even for an explicit --revision.
    existing = release_state(f"{version_tag}-irnbru.{args.revision}")
    if existing:
        release_tag = existing["tag_name"]
    if args.dry_run:
        print(f"{UPSTREAM} {tag} -> {FORK} {release_tag}")
        print("Existing release requires verification." if existing else "Would prepare source and stop for review.")
        return
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("Build/release verification requires an Apple Silicon Mac.")
    source = root / FORK.split("/")[-1]
    if not source.exists():
        run("git", "clone", "--branch", BRANCH, f"https://github.com/{FORK}.git", str(source))
    if git("remote", "get-url", "origin") != f"https://github.com/{FORK}.git":
        raise RuntimeError("Unexpected origin; refusing to alter this checkout.")
    if git("branch", "--show-current") != BRANCH:
        raise RuntimeError(f"Expected branch {BRANCH}; no branch was reset.")
    # Keep upstream tags separate from the inherited AV tags.
    ref = f"refs/irnbru-upstream/{tag}"
    run("git", "fetch", "--no-tags", f"https://github.com/{UPSTREAM}.git",
        f"refs/tags/{tag}:{ref}", cwd=source)
    upstream_sha = git("rev-parse", f"{ref}^{{commit}}")
    if pending and upstream_sha != pending["upstream"]:
        raise RuntimeError("Upstream tag changed since review handoff.")
    if existing and not existing["draft"]:
        verify_remote(existing, args.commit)
        print(f"Verified existing {release_tag}; nothing to publish.")
        return
    if not args.resume:
        if pending:
            handoff()
        if existing:
            print("A draft exists; resume with its reviewed source commit.")
            handoff()
        if run("git", "rev-parse", "-q", "--verify", "MERGE_HEAD", cwd=source, check=False).stdout.strip() == upstream_sha:
            handoff()
        clean()
        git("fetch", "--no-tags", "origin", BRANCH)
        git("merge", "--ff-only", f"origin/{BRANCH}")
        # Merge preserves published history and never requires a force push.
        result = run("git", "merge", "--no-edit", ref, cwd=source, check=False)
        if result.returncode:
            print(result.stderr, file=sys.stderr)
        elif "+bru." in release_tag and PACKAGE not in ("gh", "flyctl", "cf"):
            prepare_version_parser(source)
        handoff()
    clean()
    if git("rev-parse", "HEAD") != args.commit:
        raise RuntimeError("HEAD differs from the reviewed --commit.")
    git("merge-base", "--is-ancestor", upstream_sha, "HEAD")
    output = (root / (PACKAGE + "-releases") if PACKAGE != "gh" else root) / release_tag
    output.parent.mkdir(exist_ok=True)
    if output.exists():
        # A partial local build is kept for inspection, never silently rebuilt.
        verify_pair(output, args.commit)
    else:
        cache = build_cache()
        env = build_environment(cache)
        # Keep node_modules and Cargo targets on the build volume. Stage the
        # verified release beside its destination so rename stays atomic.
        with tempfile.TemporaryDirectory(prefix="irnbru-build-", dir=cache or root) as work, \
             tempfile.TemporaryDirectory(prefix="irnbru-stage-", dir=output.parent) as stage:
            tree = prepare_build_tree(Path(work), args.commit)

            def build(*command, **overrides):
                return run(*command, cwd=tree, env={**env, **overrides})

            artifact_dir = Path(stage) / "release"
            artifact_dir.mkdir()
            binary = artifact_dir / ARTIFACT
            if PACKAGE == "cf":
                build("pnpm", "install", "--frozen-lockfile")
                script = "packages/cli/isotope/build.sh"
                build("/bin/bash", script)
                build("/bin/bash", "packages/cli/isotope/tests/package.sh")
                build("python3", "packages/cli/isotope/tests/flows.py")
                release_dir = tree / ".irnbru-release"
                shutil.copyfile(release_dir / ARTIFACT, binary)
                node_archive, = release_dir.glob("node-v*-darwin-arm64.tar.gz")
                cf_metadata = dict(cdhash=code_hash(release_dir / "Cf.app"),
                    node=node_archive.name[len("node-v"):-len("-darwin-arm64.tar.gz")],
                    node_archive_sha256=digest(node_archive))
                build_info = {"script": script}
            elif PACKAGE in ("az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"):
                build("python3", "isotope/build.py", str(binary), release_tag[1:])
                build_info = {"script": "isotope/build.py"}
            elif PACKAGE == "flyctl":
                build("go", "test", "-mod=readonly", "./internal/irnbru", "./internal/config", "./internal/command/status")
                build("/bin/bash", "isotope/build.sh")
                shutil.copyfile(tree / ".irnbru-release" / ARTIFACT, binary)
                build_info = {"script": "isotope/build.sh"}
            else:
                for command in [("go", "test", "./..."), ("make", "lint"),
                                ("python3", "script/test-vault-keyring.py")]:
                    build(*command)
                build("go", "build", "-trimpath", "-ldflags",
                    f"-X github.com/cli/cli/v2/internal/build.Version={release_tag}",
                    "-o", str(binary), "./cmd/gh", GOOS="darwin", GOARCH="arm64",
                    CGO_ENABLED="1", MACOSX_DEPLOYMENT_TARGET="27.0")
                run("/usr/bin/codesign", "--force", "--sign", IDENTITY, "--options", "runtime",
                    "--timestamp", "--identifier", IDENTIFIER, str(binary))
                build_info = {"trimpath": True, "cgo_enabled": "1", "deployment_target": "27.0",
                              "version_ldflag": f"github.com/cli/cli/v2/internal/build.Version={release_tag}"}
            metadata = dict(schema=1, package=PACKAGE, repository=FORK, upstream_repository=UPSTREAM,
                upstream_tag=tag, upstream_commit=upstream_sha, source_commit=args.commit,
                release=release_tag, revision=args.revision, artifact=ARTIFACT,
                sha256=digest(binary), size=binary.stat().st_size, identifier=IDENTIFIER, team=TEAM,
                architecture="arm64", minimum_macos="27.0",
                approval_service=SERVICE,
                xcode=run("xcodebuild", "-version").stdout.strip(),
                build=build_info)
            if PACKAGE == "cf":
                metadata.update(cf_metadata)
            elif PACKAGE in ("az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"):
                metadata["cdhash"] = verify_bundle(binary)
            else:
                metadata["go"] = build("go", "version").stdout.strip()
            (artifact_dir / MANIFEST).write_text(json.dumps(metadata, indent=2) + "\n")
            verify_pair(artifact_dir, args.commit)
            artifact_dir.rename(output)
    publish(output)

try:
    root = args.clone_root.expanduser().resolve()
    if not args.dry_run:
        root.mkdir(parents=True, exist_ok=True)
        lock = (root / ".builder.lock").open("w")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    marker = root / "pending-review.json"
    if args.all and marker.is_file():
        pending = json.loads(marker.read_text())
        select_tool(pending["tool"])
        maintain(pending)
        if not args.dry_run:
            marker.unlink()
    for tool in TOOLS if args.all else [args.tool or "gh"]:
        select_tool(tool)
        maintain()
except (RuntimeError, OSError, ValueError, KeyError) as error:
    print(f"Isotope update stopped: {error}", file=sys.stderr)
    raise SystemExit(1)
PY
