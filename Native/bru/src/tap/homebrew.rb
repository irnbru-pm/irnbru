# The worker starts this process inside Seatbelt before delivering any tap source.
require "json"
request = JSON.parse(STDIN.read)
require "rbconfig"
resources, work, store, macos, phase, xcode = ARGV
store = request.fetch("store")
stdlib = File.join(resources, "stdlib")
RbConfig::CONFIG["rubylibdir"] = stdlib
RbConfig::CONFIG["archdir"] = File.join(stdlib, RbConfig::CONFIG.fetch("arch"))
brew = File.join(resources, "brew")
lib = File.join(brew, "Library")
$LOAD_PATH.unshift(File.join(lib, "Homebrew"), File.join(resources, "../Frameworks"))
$LOAD_PATH.concat(Dir[File.join(resources, "gems/*/gems/*/lib")])
ENV.update({
  "HOMEBREW_PREFIX" => "/opt/bru", "HOMEBREW_CELLAR" => "/opt/bru/pkg",
  "HOMEBREW_CASKROOM" => "/var/empty", "HOMEBREW_CACHE" => work, "HOMEBREW_LOGS" => work,
  "HOMEBREW_TEMP" => work, "HOMEBREW_BREW_FILE" => File.join(lib, "Homebrew/global.rb"),
  "HOMEBREW_LIBRARY" => lib, "HOMEBREW_REPOSITORY" => brew,
  "HOMEBREW_MACOS_ARM_DEFAULT_PREFIX" => "/opt/homebrew",
  "HOMEBREW_DEFAULT_PREFIX" => "/opt/homebrew", "HOMEBREW_GENERIC_DEFAULT_PREFIX" => "/usr/local",
  "HOMEBREW_DEFAULT_REPOSITORY" => brew, "HOMEBREW_DEFAULT_CACHE" => work,
  "HOMEBREW_DEFAULT_LOGS" => work, "HOMEBREW_DEFAULT_TEMP" => work,
  "HOMEBREW_BUNDLER_VERSION" => "4.0.20", "HOMEBREW_REQUIRED_RUBY_VERSION" => "4.0",
  "HOMEBREW_RUBY_WARNINGS" => "-W0", "HOMEBREW_RUBY_DISABLE_OPTIONS" => "--disable=gems,rubyopt",
  "HOMEBREW_USER_CONFIG_HOME" => "/var/empty",
  "HOMEBREW_OS_VERSION" => "macOS #{macos}",
  "HOMEBREW_SYSTEM" => "Macintosh", "HOMEBREW_PROCESSOR" => "arm64", "HOMEBREW_PHYSICAL_PROCESSOR" => "arm64",
  "HOMEBREW_MACOS_VERSION" => macos, "HOMEBREW_MACOS_NEWEST_SUPPORTED" => "27",
  "HOMEBREW_MACOS_NEWEST_UNSUPPORTED" => "28", "HOMEBREW_MACOS_OLDEST_SUPPORTED" => "15",
  "HOMEBREW_MACOS_OLDEST_ALLOWED" => "11", "HOMEBREW_VERSION" => "5",
  "HOMEBREW_API_DEFAULT_DOMAIN" => "https://formulae.brew.sh/api",
  "HOMEBREW_BOTTLE_DEFAULT_DOMAIN" => "https://ghcr.io/v2/homebrew/core",
  "HOMEBREW_BREW_DEFAULT_GIT_REMOTE" => "https://github.com/Homebrew/brew",
  "HOMEBREW_CORE_DEFAULT_GIT_REMOTE" => "https://github.com/Homebrew/homebrew-core",
  "HOMEBREW_HELP_MESSAGE" => "", "HOMEBREW_BREWED_CURL_PATH" => "/usr/bin/curl",
  "HOMEBREW_CURL_HEADER_FILE_MIN_VERSION" => "7.55.0", "HOMEBREW_USER_AGENT_CURL" => "IrnBru",
  "HOMEBREW_NO_BOOTSNAP" => "1", "HOMEBREW_NO_AUTO_UPDATE" => "1"
})
# The signed runner targets arm64 Darwin. Seed Homebrew’s sysctl cache so
# architecture selection does not need to launch a subprocess.
module Hardware
  class CPU
    @properties = {["hw.cputype"] => "16777228", ["hw.optional.arm64"] => "1"}
  end
end
require "global"
require "formulary"
owner, tap, name = store.delete_prefix("formula.").split(".", 3)
if request.fetch("path").start_with?("Casks/")
  require "cask/cask_loader"
  cask = Cask::CaskLoader.from_content(request.fetch("source"), tap: Tap.fetch(owner, tap))
  raise "unexpected cask token" unless cask.token == name
  artifacts = cask.artifacts_list
  artifacts.each do |a|
    if a[:binary]&.length == 2 && a[:binary].last.is_a?(Hash) && a[:binary].last.keys == [:target]
      a[:binary] = [a[:binary].first]
    end
    if a[:target]&.start_with?("/opt/bru/bin/")
      a[:target] = "$HOMEBREW_PREFIX/bin/" + a[:target].delete_prefix("/opt/bru/bin/")
    end
  end
  puts JSON.generate({version:cask.version.to_s, desc:cask.desc, homepage:cask.homepage, url:cask.url.to_s,
    sha256:cask.sha256.to_s, dependencies:[], conflicts:[], cask:{disabled:cask.disabled?, artifacts:,
    depends_on:cask.depends_on.to_h, conflicts_with:cask.conflicts_with, container:cask.container&.pairs,
    rename:cask.rename_list, url_specs:cask.send(:url_specs)}})
  exit
end
formula = Formulary.from_contents(name, Pathname(work)/"tap-tree"/request.fetch("path"), request.fetch("source"), tap: Tap.fetch(owner, tap))
post_install = formula.method(:post_install) if formula.post_install_defined?
hook_source = nil
if post_install
  path, = post_install.source_location
  raise "cannot review post_install outside the pinned formula" unless path == (Pathname(work)/"tap-tree"/request.fetch("path")).to_s
  first, _, last, = RubyVM::InstructionSequence.of(post_install).to_a.fetch(4).fetch(:code_location)
  hook_source = request.fetch("source").lines[(first - 1)..(last - 1)].join
  raise "invalid post_install source range" unless first.positive? && last >= first && hook_source.bytesize.between?(1, 32768)
end
python_venv = formula.is_a?(Language::Python::Virtualenv)
install_deps = formula.deps.reject(&:optional?).select do |dep|
  raise "unsupported dependency tags" unless dep.instance_of?(Dependency) && (dep.tags - [:build, :test, :recommended]).empty?
  dep.build? || !dep.test?
end
# Some macOS formulae use the system Swift compiler without an XcodeRequirement.
swift_build = request.fetch("source").match?(/^\s*system\s+["']swift["']\s*,\s*["']build["']/)
if phase == "resolve"
  raise "#{formula.full_name} #{DeprecateDisable.message(formula)}" if formula.disabled?
  bottle = if formula.bottle_defined? && formula.pour_bottle? && formula.bottle_specification.compatible_locations?
    candidate = formula.bottle_for_tag(Utils::Bottles.tag)
    # The file-only pour checks for unresolved references to the standard ARM prefix.
    candidate if candidate && %w[arm64_golden_gate all].include?(candidate.tag.to_s) &&
                 [:any, :any_skip_relocation, "/opt/homebrew/Cellar"].include?(candidate.cellar)
  end
  requirements = formula.requirements.reject { |req| req.optional? || (bottle && req.tags == [:build]) }
  requirements.each do |req|
    raise "formula platform requirements require review" unless req.tags.empty? || req.tags == [:build]
    if req.instance_of?(MacOSRequirement)
      raise "requires #{req.display_s} (host macOS #{macos})" unless req.allows?(MacOSVersion.new(macos))
    elsif req.instance_of?(ArchRequirement)
      raise "requires #{req.display_s}" unless req.platform_supported?(Utils::Bottles.tag)
    elsif req.instance_of?(XcodeRequirement)
      unless xcode && !xcode.empty? && (!req.version || Version.new(xcode) >= Version.new(req.version))
        raise "requires #{req.display_s} (selected Xcode: #{xcode.to_s.empty? ? "unavailable" : xcode})"
      end
    else
      raise "formula platform requirements require review"
    end
  end
  build_deps, runtime_deps = install_deps.partition(&:build?)
  dependencies = runtime_deps.map(&:name)
  if !bottle && ((!python_venv && !formula.resources.empty?) || !formula.stable.patches.empty?)
    raise "formula resources and patches require review"
  end
  raise "formula hooks require review" if formula.class.post_install_steps_defined?
  raise "unsupported keg-only formula" if formula.keg_only?
  artifact = bottle ? bottle.resource : formula.stable
  metadata = { desc: formula.desc, homepage: formula.homepage, version: (bottle ? formula.pkg_version : formula.version).to_s,
               url: artifact.url, sha256: artifact.checksum.to_s, dependencies: dependencies,
               conflicts: formula.conflicts.map(&:name), service: formula.class.service? }
  metadata[:git_revision] = artifact.specs[:revision] if !bottle && artifact.url.end_with?(".git") && artifact.specs[:revision] && artifact.checksum.to_s.empty?
  metadata[:xcode_build] = true if !bottle && (swift_build || requirements.any? { |r| r.instance_of?(XcodeRequirement) && r.tags == [:build] })
  metadata[:post_install] = hook_source if hook_source
  metadata[:build_dependencies] = build_deps.map(&:name) unless bottle || build_deps.empty?
  if python_venv && !bottle && !formula.resources.empty?
    metadata[:python_resources] = formula.resources.map do |resource|
      raise "resource patches require review" unless resource.patches.empty?
      {name: resource.name, url: resource.url, sha256: resource.checksum.to_s}
    end
  end
  metadata[:uncompressed] = true if !bottle && formula.stable.using == :nounzip
  metadata[:bottle_tag] = bottle.tag.to_s if bottle
  puts JSON.generate(metadata)
else
  # Formula helpers read Homebrew's default build flags from ENV. The worker
  # configures the compiler and its subprocess environment separately.
  require "extend/ENV/shared"
  ENV.extend(SharedEnvExtension)
  keg = Pathname(work)/"keg"
  archive = Pathname(work)/"archive"
  formula.define_singleton_method(:prefix) { keg }
  # Never hand a formula a writable live prefix. These names also bind the
  # staged defaults and runtime directory requests to this tap at publication.
  formula.define_singleton_method(:etc) { keg/"etc"/store }
  formula.define_singleton_method(:var) { keg/"var"/store }
  formula.define_singleton_method(:buildpath) { archive }
  formula.define_singleton_method(:opt_prefix) { Pathname("/opt/bru/opt")/store }
  # Creating share and etc ahead of time changes Pathname#install's directory
  # move semantics. Create a completion destination only when it is requested.
  %i[bash_completion zsh_completion fish_completion].each do |name|
    original = formula.method(name)
    formula.define_singleton_method(name) { original.call.tap(&:mkpath) }
  end
  require "digest"
  require "shellwords"
  slots = %w[bash zsh fish].each
  invoke = lambda do |executable, arguments, environment|
    tool = Pathname(executable.to_s)
    raise "expected an installed executable" unless tool.absolute? && tool.to_s.start_with?(keg.to_s + "/")
    slot = slots.next
    payload = { digest: Digest::SHA256.file(tool).hexdigest, size: tool.size, args: arguments.map(&:to_s),
                build_home: ENV["HOME"] == archive.to_s,
                shell: environment["SHELL"], prefix_env: ENV.select { |key, value| key.end_with?("_INSTALL") && value == (keg/"bin").to_s }.keys }
    raise "unsupported tool environment" unless (environment.keys - ["SHELL"]).empty?
    (Pathname(work)/"requests"/"#{slot}.json").write(JSON.generate(payload))
    (Pathname(work)/"requests"/slot).open("wx") {}
    answer = Pathname(work)/"answers"/slot
    sleep 0.02 until answer.file?
    (Pathname(work)/"tool-output"/slot).children.each do |generated|
      raise "unsupported tool output" unless generated.lstat.file? && generated.size <= 8*1024*1024
      FileUtils.cp(generated, archive/generated.basename)
    end
    answer.binread
  end
  # Lookups see only declared dependencies and the isolated build PATH.
  dependencies = install_deps.map(&:name)
  dep_path = Struct.new(:opt_prefix) do
    def opt_bin = opt_prefix/"bin"
    def opt_libexec = opt_prefix/"libexec"
  end
  build_aliases = request["build_aliases"] || {}
  Formula.define_singleton_method(:[]) do |dependency|
    raise "undeclared formula lookup" unless dependencies.include?(dependency)
    dep_path.new(Pathname("/opt/bru/opt")/build_aliases.fetch(dependency, dependency))
  end
  formula.define_singleton_method(:`) do |command|
    name = /\Awhich ([a-zA-Z0-9_+.@-]+)\z/.match(command)&.[](1)
    raise "unsupported shell evaluation" unless name
    result = ENV.fetch("PATH").split(":").map { |dir| Pathname(dir)/name }.find(&:executable?)
    result ? "#{result}\n" : ""
  end
  npm_args = nil
  if dependencies.include?("node")
    require "language/node"
    Language::Node.define_singleton_method(:std_npm_install_args) do |dest, ignore_scripts: true|
      raise "unsupported npm install configuration" unless ignore_scripts && dest == keg/"libexec" && Dir.pwd == archive.to_s
      npm_args = ["--global", "--ignore-scripts", "--prefix=#{dest}", archive.to_s].freeze
    end
  end
  initial_build_env = ENV.to_h
  build_count = 0
  formula.define_singleton_method(:system) do |command, *args|
    if command == "npm" && npm_args && args == ["install", *npm_args]
      (Pathname(work)/"requests/npm").open("wx") {}
      sleep 0.02 until (Pathname(work)/"answers/npm").file?
      File.rename(Pathname(work)/"npm-result", keg/"libexec")
      next true
    end
    if args.empty? && command.is_a?(String) && !command.start_with?("/") && command.match?(/\s/)
      raise "shell evaluation requires review" if command.match?(/[|&;<>()$`\n*?{}\[\]~]/)
      command, *args = Shellwords.split(command)
    end
    executable = Pathname(command.to_s)
    declared_tool = install_deps.any? { |dep| executable.dirname == Pathname("/opt/bru/opt")/build_aliases.fetch(dep.name, dep.name)/"bin" }
    staged_tool = executable.absolute? && executable.to_s.start_with?(keg.to_s + "/")
    if (swift_build && command == "swift" && args.first == "build") || declared_tool || (staged_tool && build_count.positive?) || ((install_deps.any?(&:build?) || formula.requirements.any? { |r| r.instance_of?(XcodeRequirement) && r.tags == [:build] }) && !executable.absolute?)
      requests = Pathname(work)/"requests"
      cwd = Pathname.pwd.relative_path_from(archive).to_s
      name = "build-#{build_count}"
      build_count += 1
      env = ENV.to_h.reject { |key, value| initial_build_env[key] == value }
      (requests/"#{name}.json").write(JSON.generate({argv: [command, *args].map(&:to_s), cwd:, env:}))
      (requests/name).open("wx") {}
      sleep 0.02 until (Pathname(work)/"answers"/name).file?
      [[archive, "tree"], [keg, "prefix"]].each do |dest, from|
        dest.children.each { |entry| FileUtils.remove_entry(entry) }
        (Pathname(work)/"build-work"/from).children.each do |entry|
          FileUtils.cp_r(entry, dest/entry.basename, dereference_root: false)
        end
      end
      Dir.chdir(archive/cwd) unless cwd == "."
      next true
    end
    invoke.call(command, args, {})
    true
  end
  # Homebrew constructs completion arguments and environment before this I/O boundary.
  Utils.define_singleton_method(:popen_read) do |*positional, args: [], safe: false, **options, &block|
    raise "unsupported subprocess redirection" unless !block && (options.empty? || options == {err: :err})
    words = positional + args
    env = words.first.is_a?(Hash) ? words.shift : {}
    if words.one? && words.first.is_a?(String)
      raise "shell evaluation requires review" if words.first.match?(/[|&;<>()$`\n]/)
      words = Shellwords.split(words.first)
    end
    invoke.call(words.first, words.drop(1), env)
  end
  pending_virtualenv = false
  if python_venv
    formula.define_singleton_method(:python_names) { dependencies.grep(/^python(?:@|$)/) }
    formula.define_singleton_method(:virtualenv_create) do |root, python, system_site_packages:, without_pip:|
      raise "unsupported virtualenv configuration" unless root == libexec && without_pip
      dependency = dependencies.find { |d| d.match?(/\Apython@3\.\d+\z/) && d.delete("@") == python }
      raise "virtualenv requires a declared versioned Python" unless dependency
      raise "unfinished virtualenv installation" if pending_virtualenv
      pending_virtualenv = true
      resources_in_formula = self.resources.to_a
      selected = []
      venv = Object.new
      venv.define_singleton_method(:pip_install) { |inputs| selected.concat(inputs.map { |r| resources_in_formula.index(r) || raise("unknown resource") }) }
      venv.define_singleton_method(:pip_install_and_link) do |source, link_manpages:|
        raise "unsupported virtualenv source" unless source == archive
        signal = Pathname(work)/"requests/python-options"
        signal.open("wx") { |f| f.write(JSON.generate({dependency:, selected:, system_site_packages:, link_manpages:})) }
        (Pathname(work)/"requests/python").open("wx") {}
        sleep 0.02 until (Pathname(work)/"answers/python").file?
        pending_virtualenv = false
      end
      venv
    end
  end
  Dir.chdir(archive) do
    formula.install unless request["poured"]
    if request["post_install"]
      raise "post_install source changed after approval" unless hook_source == request["post_install"]
      post_install.call
    end
  end
  raise "unfinished virtualenv installation" if pending_virtualenv
  # Homebrew marks shebang launchers and Mach-O executables executable during cleanup.
  require "cleaner"
  cleaner = Cleaner.new(formula)
  formula.bin.children.each do |path|
    next if path.symlink? || !path.file? || path.executable? || formula.skip_clean?(path)
    path.chmod(0755) if cleaner.send(:executable_path?, path)
  end if formula.bin.directory?
end

