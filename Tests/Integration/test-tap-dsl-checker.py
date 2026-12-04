#!/usr/bin/env python3
"""Exercise the agent entry point, including resume after a tap branch moves."""
import json
import os
import runpy
import shutil
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "Scripts/check-tap-dsl"
FORMULA = ROOT / "Native/bru/src/tap/terraform.rb"


def run(*args, cwd=None, env=None):
    return subprocess.check_output(args, cwd=cwd, env=env, text=True).strip()


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    upstream = root / "tap"
    state = root / "state"
    run("git", "init", "-q", upstream)
    formula = upstream / "Formula/terraform.rb"
    formula.parent.mkdir()
    # The two interpreters will resolve different dependencies in this fixture.
    original = FORMULA.read_text()
    formula.write_text(original.replace('  conflicts_with', '  depends_on "wrong" if defined?(TapVersion)\n  conflicts_with'))
    run("git", "add", ".", cwd=upstream)
    def commit():
        run("git", "-c", "user.name=Test", "-c", "user.email=test@localhost",
            "-c", "commit.gpgsign=false", "commit", "-qam", "fixture", cwd=upstream)
    commit()
    pin = run("git", "rev-parse", "HEAD", cwd=upstream)
    env = dict(os.environ, GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0=f"url.{upstream}.insteadOf",
               GIT_CONFIG_VALUE_0="https://github.com/hashicorp/homebrew-tap.git")
    cmd = [CHECK, "--state", state]
    # A bounded case replay creates an unfinished manifest, as after interruption.
    run(*cmd, "--case", "shipped/terraform", env=env)
    formula.write_text(original)
    commit()
    processes = [subprocess.Popen(cmd, stdout=subprocess.PIPE, env=env) for _ in range(2)]
    for process in processes:
        process.communicate(timeout=60)
        assert process.returncode == 1
    folder = state/(state/"active-terraform").read_text()
    manifest = json.loads((folder/"manifest.json").read_text())
    assert manifest["repos"]["tap"][1] == pin
    report = json.loads((folder/"report.json").read_text())
    assert report["cases"]["shipped/terraform"]["status"] == "match"
    diff = report["cases"]["tap/terraform"]["differences"]
    assert diff == {"dependencies": {"homebrew": [], "irnbru": ["wrong"]}}, diff
    assert report["changes"]["introduced"] == ["tap/terraform"]
    assert report["previous_run"] is None
    before = (folder/"report.json").stat().st_mtime_ns
    assert subprocess.run([*cmd, "--replay", folder.name], env=env).returncode == 1
    assert (folder/"report.json").stat().st_mtime_ns == before
    print("Pinned resume, overlapping callers, field-level drift and completed replay passed.")

    # Move both companion files after pinning. A replay must evaluate the
    # original helper and JSON, even if the current branch would fail to load.
    checker = runpy.run_path(str(CHECK))
    # Start the next day's run without waiting for midnight. Its parent remains
    # the completed pinned report, even though origin now points at the fixed recipe.
    manifest["day"] = "2000-01-01"
    (folder/"manifest.json").write_text(json.dumps(manifest))
    run(*cmd, env=env)
    latest = state/(state/"active-terraform").read_text()
    new_report = json.loads((latest/"report.json").read_text())
    assert new_report["previous_run"] == folder.name
    assert new_report["changes"] == {"introduced": [], "resolved": ["tap/terraform"], "changed": [], "removed": []}
    comparison = subprocess.run([*cmd, "--compare-to", folder.name], capture_output=True, text=True, env=env)
    assert comparison.returncode == 1, comparison
    pinned_id = comparison.stdout.split("--replay ")[1].splitlines()[0]
    pinned = json.loads((state/pinned_id/"report.json").read_bytes())
    assert pinned["previous_run"] == folder.name and pinned["cases"] == report["cases"]
    assert (state/"active-terraform").read_text() == latest.name
    def rejected(address, function):
        return {"status": "unsupported", "reason": f"Formula/tool.rb:5: undefined method `{function}' for #<Tool:{address}>"}
    changes = checker["issue_changes"]({"same": rejected("0x123", "system"), "diff": rejected("0x123", "system")},
                                       {"same": rejected("0xabc", "system"), "diff": rejected("0xabc", "patch")})
    assert changes["changed"] == ["diff"], changes
    shipped = ROOT/"Native/bru/src/tap/aws"
    shutil.copytree(shipped, upstream, dirs_exist_ok=True)
    config = upstream/"bottle-configs/ec2-instance-selector.json"
    helper = upstream/"ConfigProvider/config_provider.rb"
    data = json.loads(config.read_text())
    data["version"] = "7.8.9"
    config.write_text(json.dumps(data))
    helper.write_text(helper.read_text().replace("@config_data['version']",
                      "@config_data['version'] + (defined?(TapVersion) ? '.1' : '.2')"))
    run("git", "add", ".", cwd=upstream)
    commit()
    revision = run("git", "rev-parse", "HEAD", cwd=upstream)
    helper.write_text("raise 'wrong revision'")
    config.write_text("{}")
    commit()
    case = "aws/tap/ec2-instance-selector"
    source, inputs = checker["case_sources"](case, ["aws", "Formula/ec2-instance-selector.rb"],
                                            {"aws": [str(upstream), revision]})
    brew = checker["reference_brew"](state)
    result = checker["compare"](case, source, brew, inputs)
    assert result["differences"] == {"version": {"homebrew": "7.8.9.2", "irnbru": "7.8.9.1"}}, result
    print("Selector replay evaluated the pinned helper and JSON in both interpreters.")

    sample = FORMULA.read_text()
    def compare_fixture(source):
        return checker["compare"]("tap/terraform", source, brew)

    # Ignoring a failed subprocess return must never turn a partial install into a match.
    result = compare_fixture(sample.replace('bin.install "terraform"', 'system "required-build-step"\n    bin.install "terraform"'))
    assert result["status"] == "unsupported" and 'required-build-step' in result["reason"], result
    result = compare_fixture(sample.replace("  test do", "  private def post_install; end\n  test do"))
    assert result["status"] == "unsupported" and "post_install" in result["reason"], result
    rootless = sample.replace('  conflicts_with', '  depends_on macos: :ventura\n  conflicts_with')
    result = compare_fixture(rootless.replace("  test do", '  def caveats; "Read the release notes"; end\n  test do'))
    assert result == {"status": "match"}, result

    # Compare the three concrete invocations assembled by Homebrew with the DSL.
    tart = """class Tart < Formula
      desc "Virtual machine launcher"
      homepage "https://tart.run"
      version "1.2.3"
      url "https://example.com/tart.tar.gz"
      sha256 "%s"
      depends_on "openai/tools/softnet"
      depends_on macos: :ventura
      def install
        libexec.install Dir["*"]
        bin.write_exec_script "#{libexec}/tart.app/Contents/MacOS/tart"
        generate_completions_from_executable(libexec/"tart.app/Contents/MacOS/tart", "--generate-completion-script")
      end
    end""" % ("a" * 64)
    result = checker["compare"]("openai/tools/tart", tart, brew)
    assert result == {"status": "match"}, result
    changed = tart.replace("--generate-completion-script", "--other-command")
    assert checker["compare"]("openai/tools/tart", changed, brew)["status"] == "unsupported"
    print("Checked Tart's per-shell commands, environment, output destinations and rejection of changed arguments.")

    orchard = (FORMULA.parent/"orchard.rb").read_text()
    assert checker["compare"]("shipped/orchard", orchard, brew) == {"status": "match"}
    # A different formula with the same layout must use the same interpreter path.
    renamed = orchard.replace("Orchard", "Example").replace("orchard", "example")
    assert checker["compare"]("other/tap/example", renamed, brew) == {"status": "match"}

    tunnel = (FORMULA.parent/"tunnel-client.rb").read_text()
    assert checker["compare"]("shipped/tunnel-client", tunnel, brew) == {"status": "match"}

    eksctl = (FORMULA.parent/"popular/eksctl.rb").read_text()
    def compare_eksctl(recipe):
        return checker["compare"]("weaveworks/tap/eksctl", recipe, brew)
    assert compare_eksctl(eksctl) == {"status": "match"}
    for recipe in [eksctl.replace("completion bash", "completion bash; other"),
                   eksctl.replace("completion zsh", "completion unknown"),
                   eksctl.replace('(zsh_completion/"_eksctl").write output', ''),
                   eksctl.replace('(zsh_completion/"_eksctl")', '(bin/"eksctl")')]:
        assert compare_eksctl(recipe)["status"] == "unsupported"

    # The fixture interpreter may model only the reviewed side effects.
    stripe = (FORMULA.parent/"popular/stripe.rb").read_text()
    assert checker["compare"]("stripe/stripe-cli/stripe", stripe, brew) == {"status": "match"}
    clash = stripe.replace('rm Dir["#{bin}/{', 'rm Dir["#{bin}/{stripe,')
    assert checker["compare"]("stripe/stripe-cli/stripe", clash, brew)["status"] == "unsupported"
    unexpected_env = sample.replace('bin.install "terraform"', 'ENV["VENDOR_PATH"] = "new"\n    bin.install "terraform"')
    assert "unsupported install environment" in compare_fixture(unexpected_env)["reason"]

    # Review source-build declarations without executing a build backend.
    python_recipe = """class Example < Formula
      include Language::Python::Virtualenv
      desc "Example"
      homepage "https://example.com"
      url "https://example.com/example-1.2.tar.xz"
      sha256 "%s"
      license any_of: ["MIT", "Apache-2.0"]
      revision 2
      depends_on "python@3.13"
      depends_on "cmake" => [:build, :test]
      uses_from_macos "bison" => :build
      resource "library" do
        url "https://example.com/library-3.4.tgz"
        sha256 "%s"
      end
      deny_network_access!
      def install
        virtualenv_install_with_resources
      end
    end""" % ("a" * 64, "b" * 64)
    result = checker["compare"]("example/tools/example", python_recipe, brew)
    assert result == {"status": "requires_build", "builds": ["virtualenv_install_with_resources"],
                      "resources": ["library"]}, result
    def shipping_eval(source, major="27"):
        with checker["pinned_runtime"]() as runtime:
            return checker["evaluate"]([*checker["ruby_command"](runtime), "-e",
                (ROOT/"Native/bru/src/tap/resolve.rb").read_text(), "tap.example.example"],
                source, {"HOME": "/var/empty", "IRNBRU_MACOS_MAJOR": major})
    code, _, error = shipping_eval(python_recipe)
    assert code and "requires Python virtualenv build" in error, error

    # Comparing these declarations must never authorize their installation effects.
    for declaration, marker, trailer in [
        ('post_install_steps { unless_path_exists("state", base: :var) { run "setup", base: :bin } }',
         'post-install steps', ''),
        ('fails_with :clang do\n        build 1500\n      end', 'compiler constraint', ''),
        ('depends_on arch: :arm64', 'architecture requirement', ''),
        ('keg_only :versioned_formula', 'keg_only', ''),
        ('link_overwrite "bin/example"', 'link_overwrite', ''),
        ('patch :DATA', 'patch', '\n__END__\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n'),
        ('disable! date: "2020-01-01", because: :unmaintained', 'disabled release', ''),
    ]:
        source = python_recipe.replace("      revision 2", "      " + declaration + "\n      revision 2") + trailer
        comparison = checker["compare"]("core/example", source, brew)
        assert comparison == {"status": "match"}, (marker, comparison)
        code, _, error = shipping_eval(source)
        assert code and marker + " requires review for installation" in error, (marker, error)

    platform_recipe = """class Example < Formula
      desc "Platform fixture"
      homepage "https://example.com"
      url "https://example.com/example-1.0.tgz"
      sha256 "%s"
      on_system :linux, macos: :tahoe_or_newer do
        on_arm { depends_on "foo" }
      end
      on_golden_gate { depends_on "bar" }
      on_tahoe(:or_older) { raise "inactive release" }
      resource "active" do
        on_macos do
          url "https://example.com/active-1.0.tgz"
          sha256 "%s"
        end
      end
      resource("linux-only") { on_linux { raise "inactive resource" } }
      patch do
        on_intel { raise "inactive patch" }
      end
      def caveats
        on_arm { on_macos { return "arm64 macOS" } }
      end
      def install
        bin.install "example"
      end
    end""" % ("a" * 64, "b" * 64)
    assert checker["compare"]("core/example", platform_recipe, brew) == {"status": "match"}
    linux_caveats = platform_recipe.replace('on_arm { on_macos { return "arm64 macOS" } }',
                                           'on_linux { return "Linux only" }')
    assert checker["compare"]("core/example", linux_caveats, brew) == {"status": "match"}
    for before, after, marker in [
        ("on_tahoe(:or_older)", "on_tahoe(:older)", "unknown macOS version bound"),
        (":tahoe_or_newer", ":unreviewed_or_newer", "key not found"),
        ("on_system :linux", "on_system :arm", "unsupported on_system selector"),
        ('depends_on "bar"', 'post_install_steps { touch "state", base: :var }', "requires review"),
    ]:
        code, _, diagnostic = shipping_eval(platform_recipe.replace(before, after))
        assert code and marker in diagnostic, diagnostic
    print("Checked host selection, inactive resources and patches, and install-time rejection.")

    install_recipe = """class Example < Formula
      def install
        on_sequoia(:or_older) { bin.install "legacy" }
        on_tahoe { bin.install "tahoe" }
        on_system(:linux, macos: :golden_gate_or_newer) { on_arm { bin.install "current" } }
        on_intel { raise "wrong architecture" }
      end
    end"""
    for major, binary in [("15", "legacy"), ("26", "tahoe"), ("27", "current")]:
        code, output, diagnostic = shipping_eval(install_recipe, major)
        assert code == 0, diagnostic
        assert json.loads(output)["operations"] == [{"copy": binary, "to": "bin/" + binary}]
    code, _, diagnostic = shipping_eval(install_recipe, "28")
    assert code and "unreviewed macOS release" in diagnostic, diagnostic
