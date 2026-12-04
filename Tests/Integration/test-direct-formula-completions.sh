#!/bin/bash
# Run in the disposable macOS survey VM, after preparing Flux.
set -euo pipefail
[[ $(/usr/sbin/sysctl -n kern.hv_vmm_present) == 1 ]]
repo=$(cd "$(dirname "$0")/../.." && pwd)
tap="$repo/Native/bru/src/tap"
resources=$(cd "${1:?pass FormulaRuby.app}/Contents/Resources" && pwd -P)
flux=${2:?pass the prepared Flux executable}
work=$(mktemp -d)
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
mkdir "$work"/{archive,keg,vendor}
cp "$flux" "$work/archive/flux"
cp "$flux" "$work/vendor/flux"
echo private >"$work/private"
ruby="$resources/../MacOS/ruby"
profile="$(cat "$tap/resolve.sb" "$tap/survey-direct.sb")
(allow file-read-data (subpath (param \"RES\")))
(allow file-read* file-map-executable (literal (param \"FIDDLE\")))
(allow file-read-data file-write* (subpath (param \"ARCHIVE\")) (subpath (param \"KEG\")))
(deny file-write-setugid)"
stdlib="$resources/stdlib"
arch=("$stdlib"/arm64-darwin*)
cat >"$work/formula.rb" <<'RUBY'
class Flux < Formula
  url "https://example.org/flux-1.0.tar.gz"
  def install
    bin.install "flux"
    generate_completions_from_executable(bin/"flux", "--version", shell_parameter_format: :none, shells: [:bash])
    raise "unexpected version output" unless (bash_completion/"flux").read.start_with?("flux version ")
    begin
      File.read(buildpath.parent/"private")
      raise "unexpected access outside staging"
    rescue Errno::EPERM, Errno::EACCES
    end
    begin
      File.open(buildpath.parent/"vendor/flux", "r+") {}
      raise "unexpected writable vendor executable"
    rescue Errno::EPERM, Errno::EACCES
    end
    File.chmod(0755, bin/"flux")
    File.write(bin/"flux", "modified")
    begin
      generate_completions_from_executable(bin/"flux", "--version")
    rescue RuntimeError => e
      raise unless e.message == "completion executable differs from vendor archive"
      return
    end
    raise "modified executable accepted"
  end
end
RUBY
cd /
"$ruby" --disable=gems,rubyopt -I"$stdlib" -I"${arch[0]}" -rjson -e 'puts JSON.generate(source: File.read(ARGV.fetch(0)))' "$work/formula.rb" |
  env -i HOME=/var/empty PATH=/usr/bin:/bin /usr/bin/sandbox-exec \
    -D "RUBY=$(cd "$(dirname "$ruby")" && pwd -P)/ruby" -D "RES=$resources" -D "RUBY_STDLIB=$stdlib" \
    -D "FIDDLE=$(cd "$resources/../Frameworks" && pwd -P)/fiddle.bundle" \
    -D "ARCHIVE=$work/archive" -D "KEG=$work/keg" -D "VENDOR=$work/vendor" -D "TOOL=$work/vendor/flux" \
    -p "$profile" "$ruby" --disable=gems,rubyopt -I"$stdlib" -I"${arch[0]}" \
    -e "$(cat "$tap/homebrew.rb")" "$resources" "$work" formula.example.tap.flux "$(sw_vers -productVersion)" direct-install
cat "$work/keg/etc/bash_completion.d/flux"
