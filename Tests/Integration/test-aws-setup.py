#!/usr/bin/env python3
"""Exercise the AWS launcher's setup and metadata paths without AWS credentials or a helper."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        launcher = root / "bin/aws"
        vendor = root / "vendor/aws"
        launcher.parent.mkdir()
        vendor.parent.mkdir()
        shutil.copy(sys.argv[1], launcher)
        vendor.write_text("""#!/bin/sh
set -eu
test "$AWS_SHARED_CREDENTIALS_FILE" = /dev/null
test "$AWS_EC2_METADATA_DISABLED" = true
test -z "${AWS_ACCESS_KEY_ID:-}${AWS_SECRET_ACCESS_KEY:-}${AWS_SESSION_TOKEN:-}"
case "$1" in
configure)
    test "$HOME" != /var/empty
    test -z "${AWS_PROFILE:-}"
    mkdir -p "$HOME/.aws/sso/cache"
    echo synthetic > "$HOME/.aws/sso/cache/login"
    echo "$HOME"
    if [ "$#" -gt 2 ]; then exit 42; fi
    printf '[profile work]\\nsso_session = demo\\n' >> "$AWS_CONFIG_FILE"
    ;;
--version)
    test "$HOME" = /var/empty
    test -r "$AWS_CONFIG_FILE"
    test ! -s "$AWS_CONFIG_FILE"
    ;;
*) exit 1 ;;
esac
""")
        vendor.chmod(0o700)
        config = root / "config"
        config.write_text("[default]\nregion = us-east-1\n")
        environment = dict(AWS_CONFIG_FILE=str(config), AWS_ACCESS_KEY_ID="fixture",
                           AWS_SECRET_ACCESS_KEY="fixture", AWS_SESSION_TOKEN="fixture")
        for options, expected in [([], 0), (["--no-browser"], 42)]:
            result = subprocess.run([launcher, "configure", "sso", *options], env=environment,
                                    capture_output=True, text=True, timeout=10)
            assert result.returncode == expected, result.stderr
            home = Path(result.stdout.strip())
            assert home.name.startswith("irnbru-sso.") and not home.exists()
        assert config.read_text() == "[default]\nregion = us-east-1\n[profile work]\nsso_session = demo\n"
        subprocess.run([launcher, "--version"], check=True, env=environment, timeout=10)


if __name__ == "__main__":
    main()
