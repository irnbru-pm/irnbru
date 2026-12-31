#!/usr/bin/env python3
"""Offline catalog signer tests. No installed signer or private key required."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'Scripts'))
from internal.catalog_inputs import read_inputs

with tempfile.TemporaryDirectory() as tmp:
    executable = Path(tmp) / 'tests'
    process = root / 'Sources/CProcessInfo'
    obj = Path(tmp) / 'CProcessInfo.o'
    subprocess.run(['xcrun', 'clang', '-I', process / 'include',
                    '-c', process / 'CProcessInfo.c', '-o', obj], check=True)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-D', 'TESTING',
                    '-import-objc-header', process / 'include/CProcessInfo.h', obj, '-lbsm',
                    'Sources/IrnBruCore/ReviewedCatalog.swift', 'Scripts/internal/CatalogSigner.swift',
                    'Tests/Build/test-catalog-signer.swift', '-o', executable], cwd=root, check=True)
    subprocess.run([executable], cwd=root, input=json.dumps(read_inputs(root)).encode(), check=True)

    # The check must work on a machine with no signer. A substitute in the
    # install location must never be executed, even when it accepts no input.
    home = Path(tmp).resolve()
    env = {**os.environ, 'HOME': str(home)}
    command = root / 'Scripts/sign-core-catalog'
    signed = root / 'Native/bru/preparation/core-post-install/pins.cms'
    before = signed.read_bytes()
    subprocess.run([command, '--check'], cwd=root, env=env, check=True)
    missing = subprocess.run([command], cwd=root, env=env, capture_output=True)
    assert missing.returncode and b'install-catalog-signer' in missing.stderr
    signer = home / 'Library/Application Support/IrnBru/CatalogSigner/IrnBruCatalogSigner'
    signer.parent.mkdir(parents=True)
    signer.write_text('#!/bin/sh\ntouch "$HOME/executed"\n')
    signer.chmod(0o700)
    rejected = subprocess.run([command], cwd=root, env=env, capture_output=True)
    assert rejected.returncode and b'Invalid catalog signer identity' in rejected.stderr
    assert not (home / 'executed').exists()
    assert signed.read_bytes() == before
