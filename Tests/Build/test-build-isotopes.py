#!/usr/bin/env python3
"""Offline release-boundary tests; no credentials, signing or GitHub mutations."""
import copy
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import types
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/build-isotopes.sh"
PYTHON = SCRIPT.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
compile(PYTHON, str(SCRIPT), "exec")
scope = {}
exec(compile(PYTHON.split("parser = argparse.ArgumentParser", 1)[0], str(SCRIPT), "exec"), scope)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.context = copy.copy(scope)
        self.context.update(args=types.SimpleNamespace(revision=1), tag="v2.103.3",
                            release_tag="v2.103.3+bru.1", upstream_sha="a" * 40)
        # Function globals must refer to this test's isolated namespace.
        exec(compile(PYTHON.split("parser = argparse.ArgumentParser", 1)[0], str(SCRIPT), "exec"), self.context)

    def test_build_caches_are_scoped_to_the_build_volume(self):
        c = self.context
        with tempfile.TemporaryDirectory() as temp, patch.object(Path, "is_mount", return_value=True):
            volume = Path(temp)
            cache = c["build_cache"](volume)
            self.assertEqual(cache, volume / "Library/Caches/IrnBru/Isotopes")
            with patch.dict(os.environ, GOCACHE="/local-cache"):
                env = c["build_environment"](cache)
                self.assertEqual(os.environ["GOCACHE"], "/local-cache")
                self.assertEqual(c["build_environment"](None), dict(os.environ))
            for key in ("TMPDIR", "GOCACHE", "GOMODCACHE", "GOTMPDIR", "GOLANGCI_LINT_CACHE",
                        "CARGO_HOME", "pnpm_config_store_dir", "npm_config_cache", "BUN_INSTALL_CACHE_DIR",
                        "PIP_CACHE_DIR", "UV_CACHE_DIR", "CLANG_MODULE_CACHE_PATH"):
                with self.subTest(key=key):
                    path = Path(env[key])
                    self.assertEqual(path.parent, cache)
                    self.assertTrue(path.is_dir())

    def test_missing_tundra_stops_builds_on_pangolin_only(self):
        with tempfile.TemporaryDirectory() as temp:
            volume = Path(temp) / "Tundra"
            with patch("platform.node", return_value="Pangolin.local"):
                with self.assertRaisesRegex(RuntimeError, "Mount .*Tundra"):
                    self.context["build_cache"](volume)
            with patch("platform.node", return_value="other.local"):
                self.assertIsNone(self.context["build_cache"](volume))
            self.assertFalse(volume.exists())

    def test_manifest_binding_and_bytes(self):
        c = self.context
        c["verify_binary"] = lambda path: None
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            binary = root / c["ARTIFACT"]
            binary.write_bytes(b"signed fixture")
            metadata = dict(schema=1, package="gh", repository=c["FORK"],
                upstream_repository=c["UPSTREAM"], upstream_tag=c["tag"],
                upstream_commit=c["upstream_sha"], release=c["release_tag"], revision=1,
                artifact=c["ARTIFACT"], identifier=c["IDENTIFIER"], team=c["TEAM"],
                architecture="arm64", minimum_macos="27.0",
                approval_service="dev.mxcl.irnbru.approval", source_commit="b" * 40,
                sha256=c["digest"](binary), size=binary.stat().st_size)
            manifest = root / c["MANIFEST"]
            manifest.write_text(json.dumps(metadata))
            c["verify_pair"](root, "b" * 40)
            with self.assertRaisesRegex(RuntimeError, "reviewed source"):
                c["verify_pair"](root, "c" * 40)
            for key in ("upstream_commit", "release", "team", "approval_service"):
                altered = dict(metadata, **{key: "wrong"})
                manifest.write_text(json.dumps(altered))
                with self.assertRaises(RuntimeError):
                    c["verify_pair"](root, "b" * 40)
            manifest.write_text(json.dumps(metadata))
            binary.write_bytes(b"tampered")
            with self.assertRaisesRegex(RuntimeError, "digest/size"):
                c["verify_pair"](root, "b" * 40)

    def test_fly_archive_rejects_traversal_and_links_before_execution(self):
        c = self.context
        c.update(PACKAGE="flyctl", run=lambda *a: self.fail("unverified code reached verifier"))
        for name, kind in [("Fly.app/../outside", tarfile.REGTYPE), ("Fly.app/redirect", tarfile.SYMTYPE)]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temp:
                path = Path(temp) / "fly.tar.gz"
                with tarfile.open(path, "w:gz") as archive:
                    member = tarfile.TarInfo(name)
                    member.type = kind
                    archive.addfile(member)
                with self.assertRaisesRegex(ValueError, "Unexpected flyctl"):
                    c["verify_binary"](path)

    def test_prepare_fork_version_parser_before_review(self):
        with tempfile.TemporaryDirectory() as temp:
            tree = Path(temp)
            script = tree / "isotope/build.py"
            script.parent.mkdir()
            script.write_text("assert version.split('-irnbru.')[0] == version.split('-')[0] == '2.3.4'")
            self.context["prepare_version_parser"](tree)
            exec(script.read_text(), {"version": "2.3.4+bru.10"})

    def test_draft_lookup_after_tag_404(self):
        c = self.context
        draft = {"tag_name": c["release_tag"], "draft": True, "assets": []}
        calls = []
        def api(endpoint):
            calls.append(endpoint)
            return [draft] if "?" in endpoint else None
        c["api"] = api
        self.assertEqual(c["release_state"](), draft)
        self.assertEqual(len(calls), 2)

    def test_downloaded_binary_gets_executable_permission(self):
        c = self.context
        release = {"prerelease": False, "tag_name": c["release_tag"],
                   "assets": [{"name": c["ARTIFACT"]}, {"name": c["MANIFEST"]}]}
        def run(*args):
            if args[:3] == ("gh", "release", "download"):
                directory = Path(args[args.index("--dir") + 1])
                binary = directory / c["ARTIFACT"]
                binary.write_bytes(b"fixture")
                binary.chmod(0o644)
                return types.SimpleNamespace(stdout="", stderr="")
            return types.SimpleNamespace(stdout="b" * 40 + " refs/tags/release", stderr="")
        def verify(directory, source):
            self.assertEqual((directory / c["ARTIFACT"]).stat().st_mode & 0o777, 0o500)
            self.assertEqual((directory / c["ARTIFACT"]).read_bytes(), b"fixture")
            return {"source_commit": "b" * 40}
        c.update(run=run, verify_pair=verify)
        c["verify_remote"](release, "b" * 40)

    def test_runtime_requirements(self):
        c = self.context
        config = dict(flags="0x10000", entitlements="", architecture="arm64",
                      version=c["release_tag"], invalid_signature=False)
        def run(*args):
            if "--verify" in args:
                self.assertTrue(args[args.index("-R") + 1].startswith("=anchor "))
                if config["invalid_signature"]:
                    raise RuntimeError("signature invalid")
                return types.SimpleNamespace(stdout="", stderr="")
            if "--verbose=4" in args:
                return types.SimpleNamespace(stdout="", stderr="flags=" + config["flags"])
            if "--entitlements" in args:
                return types.SimpleNamespace(stdout=config["entitlements"], stderr="")
            if "-archs" in args:
                return types.SimpleNamespace(stdout=config["architecture"], stderr="")
            return types.SimpleNamespace(stdout=config["version"], stderr="")
        c["run"] = run
        c["verify_binary"](Path("/fixture"))
        for key, bad in [("flags", "0x0"), ("architecture", "x86_64"),
                         ("version", "other"), ("invalid_signature", True),
                         ("entitlements", '<?xml version="1.0"?><plist><dict><key>debug</key><true/></dict></plist>')]:
            saved = config[key]
            config[key] = bad
            with self.assertRaises(RuntimeError):
                c["verify_binary"](Path("/fixture"))
            config[key] = saved

    def test_cf_prerelease_tracks_upstream_tag(self):
        c = self.context
        c.update(PACKAGE="cf", tag="cf@1.0.0-rc.4")
        self.assertTrue(c["prerelease"]())
        c["tag"] = "cf@1.0.0"
        self.assertFalse(c["prerelease"]())

    def test_builder_reexecutes_bru_from_path_and_preserves_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            bru = root / "bru"
            bru.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\nexit 23\n")
            bru.chmod(0o755)
            env = dict(os.environ, PATH=str(root))
            env.pop("AV_RUN", None)
            command = ["/bin/bash", str(SCRIPT), "--dry-run", "--revision", "3"]
            result = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 23, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["run", str(SCRIPT), "--dry-run", "--revision", "3"])
            bru.unlink()
            result = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 127)

    def test_dry_run_and_api_failure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            gh = root / "gh"
            gh.write_text("""#!/bin/sh
case "$*" in
  *cloudflare/cf/releases/latest*) echo '{"tag_name":"cf@1.0.0-rc.4","draft":false,"prerelease":false}' ;;
  *irnbru-pm/cf/releases[?]*) echo '[]' ;;
  *irnbru-pm/cf/releases/tags/v1.0.0-rc.4+bru.1) echo '{"tag_name":"v1.0.0-rc.4+bru.1","draft":false,"prerelease":true}' ;;
  *firebase/firebase-tools/releases/latest*) echo '{"tag_name":"v15.37.0","draft":false,"prerelease":false}' ;;
  *PostHog/hog/releases/latest*) echo '{"tag_name":"v1.3.4","draft":false,"prerelease":false}' ;;
  *supabase/cli/releases/latest*) echo '{"tag_name":"v3.4.0","draft":false,"prerelease":false}' ;;
  *jaraco/keyring/releases/latest*) echo '{"tag_name":"v25.7.0","draft":false,"prerelease":false}' ;;
  *railwayapp/cli/releases/latest*) echo '{"tag_name":"v5.75.0","draft":false,"prerelease":false}' ;;
  *Azure/azure-cli/releases/latest*) echo '{"tag_name":"azure-cli-2.93.0","draft":false,"prerelease":false}' ;;
  *digitalocean/doctl/releases/latest*) echo '{"tag_name":"v2.8.0","draft":false,"prerelease":false}' ;;
  *irnbru-pm/azure-cli/releases/tags/*|*irnbru-pm/doctl/releases/tags/*|*irnbru-pm/vercel/releases/tags/*|*irnbru-pm/firebase-tools/releases/tags/*|*irnbru-pm/hog/releases/tags/*|*irnbru-pm/supabase-cli/releases/tags/*|*irnbru-pm/railway-cli/releases/tags/*|*irnbru-pm/keyring/releases/tags/*) echo 'HTTP 404' >&2; exit 1 ;;
  *irnbru-pm/azure-cli/releases[?]*|*irnbru-pm/doctl/releases[?]*|*irnbru-pm/vercel/releases[?]*|*irnbru-pm/firebase-tools/releases[?]*|*irnbru-pm/hog/releases[?]*|*irnbru-pm/supabase-cli/releases[?]*|*irnbru-pm/railway-cli/releases[?]*|*irnbru-pm/keyring/releases[?]*) echo '[]' ;;
  *superfly/flyctl/releases/latest*) echo '{"tag_name":"v0.5.16","draft":false,"prerelease":false}' ;;
  *irnbru-pm/flyctl/releases[?]*) echo '[]' ;;
  *irnbru-pm/flyctl/releases/tags/*) echo 'HTTP 404' >&2; exit 1 ;;
  *cli/cli/releases/latest*) echo '{"tag_name":"v2.103.3","draft":false,"prerelease":false}' ;;
  *irnbru-pm/gh-cli/releases[?]*) echo '[{"tag_name":"v2.103.3+bru.6"},{"tag_name":"v2.103.3-irnbru.7"}]' ;;
  *irnbru-pm/gh-cli/releases/tags/*)
    echo "HTTP ${FIXTURE_STATUS:-404}" >&2; exit 1 ;;
  *) echo "unexpected invocation" >&2; exit 99 ;;
esac
""")
            gh.chmod(0o755)
            git = root / "git"
            git.write_text("#!/bin/sh\nprintf '%s\n' 'fixture refs/tags/vercel@58.4.4' 'fixture refs/tags/vercel@9.0.0'\n")
            git.chmod(0o755)
            env = dict(os.environ, AV_RUN="1", PATH=str(root) + ":" + os.environ["PATH"])
            command = ["bash", str(SCRIPT), "--dry-run", "--clone-root", str(root / "clones")]
            result = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("stop for review", result.stdout)
            self.assertFalse((root / "clones").exists())
            fly = subprocess.run(command + ["--tool", "flyctl", "--revision", "2"], env=env, capture_output=True, text=True)
            self.assertEqual(fly.returncode, 0, fly.stderr)
            self.assertIn("superfly/flyctl v0.5.16 -> irnbru-pm/flyctl v0.5.16+bru.2", fly.stdout)
            self.assertFalse((root / "clones").exists())
            cf = subprocess.run(command + ["--tool", "cf"], env=env, capture_output=True, text=True)
            self.assertEqual(cf.returncode, 0, cf.stderr)
            self.assertIn("cloudflare/cf cf@1.0.0-rc.4 -> irnbru-pm/cf v1.0.0-rc.4+bru.1", cf.stdout)
            self.assertIn("Existing release requires verification", cf.stdout)
            self.assertFalse((root / "clones").exists())
            for tool in self.context["TOOLS"]:
                pin = root / "Isotopes" / ("fly" if tool == "flyctl" else tool) / "release.json"
                pin.parent.mkdir(parents=True)
                release = "v0.5.16+bru.2" if tool == "flyctl" else "v0.0.0-irnbru.1"
                pin.write_text(json.dumps({"release": release}))
            daily = subprocess.run(command + ["--all"], cwd=root, env=env, capture_output=True, text=True)
            self.assertEqual(daily.returncode, 0, daily.stderr)
            self.assertIn("Azure/azure-cli azure-cli-2.93.0 -> irnbru-pm/azure-cli v2.93.0+bru.1", daily.stdout)
            self.assertIn("digitalocean/doctl v2.8.0 -> irnbru-pm/doctl v2.8.0+bru.1", daily.stdout)
            for fork, version in [("vercel", "58.4.4"), ("firebase-tools", "15.37.0"),
                                  ("hog", "1.3.4"), ("supabase-cli", "3.4.0"), ("railway-cli", "5.75.0"), ("keyring", "25.7.0")]:
                self.assertIn(f"irnbru-pm/{fork} v{version}+bru.1", daily.stdout)
            self.assertIn("gh-cli v2.103.3-irnbru.7", daily.stdout)
            self.assertIn("pm/cf v1.0.0-rc.4+bru.1", daily.stdout)
            self.assertIn("pm/flyctl v0.5.16+bru.2", daily.stdout)
            self.assertFalse((root / "clones").exists())
            env["FIXTURE_STATUS"] = "401"
            result = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("401", result.stderr)
            self.assertFalse((root / "clones").exists())

    def test_daily_handoff_records_only_the_pinned_review(self):
        c = self.context
        c["args"].all = True
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            c.update(root=root, source=root / "gh-cli")
            with self.assertRaises(SystemExit) as stopped:
                c["handoff"]()
            self.assertEqual(stopped.exception.code, 75)
            self.assertEqual(json.loads((root / "pending-review.json").read_text()),
                             dict(tool="gh", tag=c["tag"], revision=1, upstream=c["upstream_sha"]))

    def test_interrupted_upload_resumes_without_replacing_assets(self):
        c = self.context
        c["args"].commit = "b" * 40
        c.update(source=Path("/fixture"), existing=None,
                 clean=lambda: None, git=lambda *args: "b" * 40)
        remote = {"value": None}
        uploads = []
        fail = {"manifest": True}
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / c["ARTIFACT"]).write_bytes(b"signed fixture")
            (root / c["MANIFEST"]).write_bytes(b"manifest fixture")
            def api(endpoint):
                return remote["value"]
            def run(*args, **kwargs):
                if args[:3] == ("gh", "release", "create"):
                    remote["value"] = {"tag_name": c["release_tag"], "draft": True, "assets": []}
                elif args[:3] == ("gh", "release", "upload"):
                    name = Path(args[4]).name
                    if name == c["MANIFEST"] and fail["manifest"]:
                        raise RuntimeError("connection interrupted")
                    uploads.append(name)
                    remote["value"]["assets"].append({"name": name})
                elif args[:3] == ("gh", "release", "download"):
                    name = args[args.index("--pattern") + 1]
                    directory = Path(args[args.index("--dir") + 1])
                    (directory / name).write_bytes((root / name).read_bytes())
                elif args[:3] == ("gh", "release", "edit"):
                    remote["value"]["draft"] = False
                return types.SimpleNamespace(stdout="", stderr="")
            c.update(api=api, run=run, verify_remote=lambda *args: None)
            with self.assertRaisesRegex(RuntimeError, "interrupted"):
                c["publish"](root)
            self.assertEqual(uploads, [c["ARTIFACT"]])
            c["existing"] = remote["value"]
            fail["manifest"] = False
            c["publish"](root)
            self.assertEqual(uploads, [c["ARTIFACT"], c["MANIFEST"]])
            self.assertFalse(remote["value"]["draft"])

    def test_cloud_credential_failure_stops_publication_before_push(self):
        c = self.context
        c["args"].commit = "b" * 40
        c.update(source=Path("/fixture/source"), clean=lambda: None, git=lambda *args: c["args"].commit)
        output = Path("/fixture/release")
        for tool in ("firebase", "railway", "hog", "supabase", "vercel"):
            with self.subTest(tool=tool):
                c["select_tool"](tool)

                def run(*args, **kwargs):
                    self.assertEqual(args[1:], ("Tests/Integration/test-cloud-workers.py", output / c["ARTIFACT"]))
                    raise RuntimeError("credential check failed")

                c["run"] = run
                with self.assertRaisesRegex(RuntimeError, "credential check failed"):
                    c["publish"](output)

    def test_conflicting_draft_asset_is_not_overwritten(self):
        c = self.context
        c["args"].commit = "b" * 40
        release = {"tag_name": c["release_tag"], "draft": True, "assets": [{"name": c["ARTIFACT"]}]}
        c.update(source=Path("/fixture"), existing=release,
                 clean=lambda: None, git=lambda *args: "b" * 40,
                 api=lambda endpoint: release)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / c["ARTIFACT"]).write_bytes(b"local")
            def run(*args, **kwargs):
                if args[:3] == ("gh", "release", "download"):
                    directory = Path(args[args.index("--dir") + 1])
                    (directory / c["ARTIFACT"]).write_bytes(b"different remote bytes")
                elif args[:2] != ("git", "push"):
                    self.fail(f"Unexpected mutation: {args}")
                return types.SimpleNamespace(stdout="", stderr="")
            c["run"] = run
            with self.assertRaisesRegex(RuntimeError, "no asset was replaced"):
                c["publish"](root)

    def test_snapshot_interpreter_remains_alive(self):
        self.assertIn('/usr/bin/python3 - "$@"', SCRIPT.read_text())
        self.assertNotIn('exec /usr/bin/python3', SCRIPT.read_text())

    def test_vercel_build_uses_a_detached_checkout_of_the_reviewed_commit(self):
        c = self.context
        c["select_tool"]("vercel")
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            c["run"]("git", "init", "-q", str(root))
            tracked = root / "package.json"
            tracked.write_text("{}")
            c["run"]("git", "add", tracked.name, cwd=root)
            c["run"]("git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test",
                     "-c", "commit.gpgsign=false", "commit", "-qm", "Reviewed", cwd=root)
            commit = c["run"]("git", "rev-parse", "HEAD", cwd=root).stdout.strip()
            tracked.write_text('{"name":"unreviewed"}')
            work = root / "build"
            work.mkdir()
            c["source"] = root
            tree = c["prepare_build_tree"](work, commit)
            self.assertTrue((tree / ".git").is_dir())
            head = c["run"]("git", "rev-parse", "HEAD", cwd=tree).stdout.strip()
            self.assertEqual(head, commit)
            self.assertEqual((tree / "package.json").read_text(), "{}")
            self.assertEqual(c["run"]("git", "branch", "--show-current", cwd=tree).stdout, "")

    def test_no_mutating_force_or_clobber(self):
        # Guard against accidentally carrying over the old tap builder's behavior.
        for option in ('"--force-with-lease"', '"--clobber"', '"clean", "-fd"', '"tag", "-f"'):
            self.assertNotIn(option, PYTHON)


if __name__ == "__main__":
    unittest.main()
