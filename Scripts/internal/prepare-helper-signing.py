#!/usr/bin/env python3
"""Validate the helper's local profile and emit only its required entitlements."""
import datetime
import hashlib
import pathlib
import plistlib
import subprocess
import sys

def require(condition, message):
    if not condition:
        raise SystemExit(message)

profile, output, identity = sys.argv[1:]
team = "ZU76A67LGU"
app_id = team + ".dev.mxcl.irnbru.helper"
data = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", profile], stderr=subprocess.DEVNULL))
allowed = data["Entitlements"]
require(data["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), "Profile expired")
require(data["TeamIdentifier"] == [team] and data.get("ProvisionsAllDevices"), "Not our Developer ID profile")
require(allowed.get("com.apple.application-identifier") == app_id, "Profile does not authorize dev.mxcl.irnbru.helper")
require(allowed.get("com.apple.developer.team-identifier") == team, "Wrong signing team")
require(not allowed.get("get-task-allow") and not allowed.get("com.apple.security.get-task-allow"), "Debug profile forbidden")
require(any(group in [app_id, team + ".*"] for group in allowed.get("keychain-access-groups", [])), "Private Keychain group unavailable")
identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
require(any(hashlib.sha1(c).hexdigest().upper() in line and (f'"{identity}"' in line or identity.upper() in line)
           for c in data["DeveloperCertificates"] for line in identities.splitlines()), "Profile does not include selected signing identity")
pathlib.Path(output).write_bytes(plistlib.dumps({
    "com.apple.application-identifier": app_id,
    "com.apple.developer.team-identifier": team,
    "keychain-access-groups": [app_id],
    "com.apple.security.get-task-allow": False,
}))
