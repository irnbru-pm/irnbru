#!/usr/bin/env python3
import importlib.util
import json
from pathlib import Path
import tempfile
import types
import unittest

spec = importlib.util.spec_from_file_location("prepare_gh", Path(__file__).resolve().parents[2] / "Isotopes/gh/prepare.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class ReleasePinTests(unittest.TestCase):
    def test_pin_rejects_wrong_identity_and_unsafe_version(self):
        pin = module.read_pin(module.ROOT / "Isotopes/gh/release.json")
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "pin.json"
            for key, value in [("repository", "other/repo"), ("release", "../other"),
                               ("size", 0), ("sha256", "bad"), ("team", "OTHER"),
                               ("source_commit", "short"), ("upstream_tag", "v1.0.0"), ("revision", pin["revision"] + 1),
                               ("identifier", "com.automicvault.av5.gh"),
                               ("approval_service", "com.automicvault.av5.approval")]:
                with self.subTest(key=key):
                    path.write_text(json.dumps(dict(pin, **{key: value})))
                    with self.assertRaises(ValueError):
                        module.read_pin(path)

    def test_tampering_is_rejected_before_signature_check(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "gh"
            path.write_bytes(b"modified")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                module.verify(path, dict(size=8, sha256="0" * 64))

    def test_cached_release_and_failed_download_preserve_catalog(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for directory in ["Isotopes/gh", "Build/catalog", "Sources/IrnBruInstallation"]:
                (root / directory).mkdir(parents=True)
            pin = module.read_pin(module.ROOT / "Isotopes/gh/release.json")
            data = b"signed fixture"
            pin.update(size=len(data), sha256=module.hashlib.sha256(data).hexdigest())
            (root / "Isotopes/gh/release.json").write_text(json.dumps(pin))
            artifact = root / "Build/catalog/gh"
            artifact.write_bytes(data)
            original = module.command
            calls = []
            def command(*args):
                calls.append(args)
                if args[0].endswith("curl"):
                    Path(args[args.index("--output") + 1]).write_bytes(b"wrong download")
                if "-archs" in args:
                    return types.SimpleNamespace(stdout="arm64", stderr="")
                return types.SimpleNamespace(stdout="", stderr="flags=0x10000(runtime)")
            module.command = command
            try:
                module.prepare(root)
                self.assertFalse(any(args[0].endswith("curl") for args in calls))
                catalog = root / "Sources/IrnBruInstallation/GeneratedCatalog.swift"
                previous = catalog.read_bytes()
                timestamp = catalog.stat().st_mtime_ns
                module.prepare(root)
                self.assertEqual(catalog.read_bytes(), previous)
                self.assertEqual(catalog.stat().st_mtime_ns, timestamp)
                self.assertIn(b'version: "v2.103.3"', previous)
                pin["release"] = f'{pin["upstream_tag"]}+bru.{pin["revision"]}'
                (root / "Isotopes/gh/release.json").write_text(json.dumps(pin))
                module.prepare(root)
                previous = catalog.read_bytes()
                self.assertIn(f'version: "{pin["release"]}"'.encode(), previous)
                artifact.write_bytes(b"old cached release")
                with self.assertRaises(ValueError):
                    module.prepare(root)
                self.assertEqual(catalog.read_bytes(), previous)
                self.assertEqual(artifact.read_bytes(), b"old cached release")
            finally:
                module.command = original


if __name__ == "__main__":
    unittest.main()
