# brew ruby loads its own Formula and Pathname implementation. Enter confinement
# before loading any tap code or asking Homebrew to invoke the install method.
require "formulary"
require "cleaner"
require "fiddle/import"
require "json"
require "tmpdir"
require "fileutils"
require "digest/sha2"

module Seatbelt
  extend Fiddle::Importer
  dlload "/usr/lib/libsandbox.dylib"
  extern "int sandbox_init(const char *, unsigned long long, void *)"
end

source = STDIN.read
request = JSON.parse(source)
source = request.fetch("source")
name = request.fetch("name")
work = Pathname(request.fetch("work")).realpath
stdlib = [RbConfig::CONFIG.fetch("prefix"), HOMEBREW_LIBRARY_PATH.realpath.to_s]
reads = stdlib.map { |p| "(subpath #{p.to_json})" }.join(" ")
profile = <<~SB
  (version 1)
  (deny default)
  (allow sysctl-read file-read-metadata)
  (allow file-read* file-map-executable (literal "/") (subpath "/System") (subpath "/usr/lib") (literal "/dev/urandom") #{reads})
  (allow file-read* file-write* (subpath #{work.to_s.to_json}))
SB
if request["real_completions"]
  pins = JSON.parse((Pathname(__dir__)/"../../Sources/IrnBruInstallation/ReviewedCompletions.json").read)
  store = "tap.#{request.fetch("owner")}.#{name}"
  references = JSON.parse((Pathname(__dir__)/"../../Tests/Integration/homebrew-completion-references.json").read)
  reference = references[name]
  pin = pins[store] || (reference if reference && reference["qualified"].split("/").first == request.fetch("owner"))
  if pin.nil?
    archives = JSON.parse((Pathname(__dir__)/"../../Sources/IrnBruInstallation/PopularArchives.json").read)
    archive = archives.fetch(name)
    abort "unexpected generated file reference" unless archive["store"] == store && archive["generated"]
    binary = archive.fetch("files").fetch(0)
    pin = {"binary" => binary.fetch("to"), "binary_sha256" => binary.fetch("digest"), "formula_sha256" => archive.fetch("formula_sha256")}
  end
  binary = pin.fetch("binary")
  archive_member = binary.split("/", 2).last
  abort "unexpected completion reference inputs" unless
    Digest::SHA256.hexdigest(source) == pin.fetch("formula_sha256") &&
    Digest::SHA256.file(work/"archive"/archive_member).hexdigest == pin.fetch("binary_sha256") &&
    request.fetch("members").empty?
  profile += <<~SB
    (allow process-fork)
    (allow process-exec file-map-executable (literal #{(work/"keg"/binary).to_s.to_json}))
    (allow file-read* file-map-executable (subpath "/private/var/select") (subpath "/private/var/db/dyld") (literal "/dev/null"))
  SB
end
Dir.chdir(work)
abort "cannot confine Homebrew reference" unless Seatbelt.sandbox_init(profile, 0, nil).zero?
formula = Formulary.from_contents(name, work/request.fetch("formula_path", "#{name}.rb"), source)
model = {"version" => formula.version.to_s, "url" => formula.stable.url,
         "dependencies" => formula.deps.reject { |dep| dep.build? || dep.test? }.map(&:name), "conflicts" => formula.conflicts.map(&:name),
         "desc" => formula.desc, "homepage" => formula.homepage}
model["sha256"] = formula.stable.checksum.to_s if formula.stable.checksum
unless formula.stable.compiler_failures.empty?
  model["compiler_failures"] = formula.stable.compiler_failures.map do |failure|
    {"type" => failure.type, "version" => failure.version.to_s,
     "exact_major" => failure.instance_variable_get(:@exact_major_match)}
  end
end
model["post_install_steps"] = formula.class.post_install_steps if formula.post_install_steps_defined?
if info = formula.pypi_packages_info
  model["pypi_packages"] = {"package_name" => info.package_name, "extra_packages" => info.extra_packages,
    "exclude_packages" => info.exclude_packages, "dependencies" => info.dependencies}
end
if request["metadata"]
  model["link_overwrite"] = formula.class.link_overwrite_paths.to_a.sort unless formula.class.link_overwrite_paths.empty?
  model["keg_only"] = formula.keg_only_reason.to_hash if formula.keg_only_reason
  [:deprecate, :disable].each do |key|
    args = formula.class.public_send("#{key}_args")
    next unless args
    model[key.to_s] = {"date" => args[:date], "reason" => args[:because],
      "replacement_formula" => args[:replacement_formula], "replacement_cask" => args[:replacement_cask]}
  end
  unless formula.stable.patches.empty?
    model["patches"] = formula.stable.patches.map do |patch|
      details = {"strip" => patch.strip}
      if patch.is_a?(DATAPatch)
        formula.path.dirname.mkpath
        formula.path.binwrite(source)
        patch.path = formula.path
        details["data_sha256"] = Digest::SHA256.hexdigest(patch.contents)
      elsif patch.is_a?(StringPatch)
        details["inline_sha256"] = Digest::SHA256.hexdigest(patch.contents)
      elsif patch.is_a?(LocalPatch)
        local = {"file" => patch.file.to_s}
        local["type"] = patch.type if patch.type
        local["resolves"] = patch.resolves unless patch.resolves.empty?
        details["local"] = local
      elsif patch.is_a?(ExternalPatch)
        r = patch.resource
        resource = {"url" => r.url, "sha256" => r.checksum.to_s}
        resource["type"] = r.type if r.type
        resource["resolves"] = r.resolves unless r.resolves.empty?
        resource["apply"] = r.patch_files.map(&:to_s) unless r.patch_files.empty?
        resource["mirrors"] = r.mirrors unless r.mirrors.empty?
        details["resource"] = resource
      else
        raise "unknown Homebrew patch type"
      end
      details
    end
  end
end
if request["metadata"]
  declared = formula.class.instance_methods(false) + formula.class.private_instance_methods(false)
  other = declared - [:initialize, :install, :caveats, :test]
  model["other_methods"] = other.map(&:to_s).sort unless other.empty?
end
system_deps = formula.declared_deps.select(&:uses_from_macos?)
model["system_dependencies"] = system_deps.map { |dep| {"name" => dep.name, "tags" => dep.tags, "bounds" => dep.bounds} } unless system_deps.empty?
tagged = formula.deps.reject { |dep| dep.tags.empty? }
model["tagged_dependencies"] = tagged.map { |dep| {"name" => dep.name, "tags" => dep.tags} } unless tagged.empty?
model["revision"] = formula.revision unless formula.revision.zero?
model["compatibility_version"] = formula.class.compatibility_version if formula.class.compatibility_version
model["mirrors"] = formula.stable.mirrors unless formula.stable.mirrors.empty?
model["url_specs"] = formula.stable.specs unless formula.stable.specs.empty?
model["no_autobump"] = formula.no_autobump_message if formula.no_autobump_message
model["using"] = formula.stable.using if formula.stable.using
offline = [:build, :test, :postinstall].reject { |p| formula.class.network_access_allowed?(p) }
model["offline_phases"] = offline unless offline.empty?
unless formula.resources.empty?
  model["resources"] = formula.resources.to_h do |r|
    fields = {"url" => r.url, "version" => r.version&.to_s}
    fields["sha256"] = r.checksum.to_s if r.checksum
    fields["url_specs"] = r.specs unless r.specs.empty?
    fields["test"] = true if r.test?
    fields["mirrors"] = r.mirrors unless r.mirrors.empty?
    [r.name, fields]
  end
end
model["service_declared"] = true if formula.class.service?
model["preserve_rpath"] = true if formula.preserve_rpath?
model["version_scheme"] = formula.version_scheme unless formula.version_scheme.zero?
model["license"] = formula.license if formula.license
requirements = formula.requirements.map do |req|
  if req.is_a?(XcodeRequirement) && req.build?
    req.version ? "build: xcode >= #{req.version}" : "build: xcode"
  elsif req.is_a?(XcodeRequirement)
    "xcode >= #{req.version}"
  elsif req.is_a?(ArchRequirement)
    "arch: #{req.arch}"
  elsif req.is_a?(MacOSRequirement)
    req.version ? "macos #{req.comparator} #{req.version.to_sym}" : "macos"
  else
    req.name
  end
end
model["requirements"] = requirements unless requirements.empty?
if request["metadata"] && formula.stable.bottle_defined?
  spec = formula.bottle_specification
  files = spec.collector.tags.to_h do |tag|
    bottle = spec.collector.specification_for(tag)
    entry = {"sha256" => bottle.checksum.to_s}
    entry["cellar"] = bottle.cellar unless bottle.cellar == tag.default_cellar
    entry["manifest_sha256"] = bottle.manifest_checksum.to_s if bottle.manifest_checksum
    [tag.to_sym, entry]
  end
  meta = {"files" => files, "rebuild" => spec.rebuild}
  meta["root_url"] = spec.root_url unless spec.root_url == BottleSpecification.new.root_url
  meta["manifest_sha256"] = spec.manifest_sha256 if spec.manifest_sha256
  model["bottle_metadata"] = meta
end
if tag = request["bottle_tag"]
  spec = formula.bottle_specification
  checksum = spec.checksums.find { |item| item.fetch("tag") == tag.to_sym }.fetch("digest")
  model["bottle"] = {"tag" => tag, "root_url" => spec.root_url, "sha256" => checksum.to_s}
end
if request.fetch("install")
  formula.define_singleton_method(:prefix) { work/"keg" }
  formula.define_singleton_method(:opt_prefix) { Pathname("/opt/bru/opt")/request.fetch("opt_store", "tap.#{request.fetch('owner')}.#{name}") }
  stage = work/"archive"
  formula.define_singleton_method(:buildpath) { stage }
  stage.mkpath
  Dir.chdir(stage)
  request.fetch("members").each do |path, member|
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, member.fetch("bytes"))
    File.chmod(member.fetch("executable") ? 0755 : 0644, path)
  end
  [formula.bash_completion, formula.zsh_completion, formula.fish_completion].each(&:mkpath)
  if request["record_builds"]
    # Independently observe the loaded Homebrew mixin and its call in the recipe.
    raise "missing virtualenv implementation" unless formula.is_a?(Language::Python::Virtualenv)
    formula.define_singleton_method(:virtualenv_install_with_resources) do
      (model["required_builds"] ||= []) << "virtualenv_install_with_resources"
    end
  end
  if request["record_commands"]
    # Exercise Homebrew's shell selection, environment, argv and output routing.
    # Survey inputs never get permission to execute an archive member.
    formula.define_singleton_method(:system) do |tool, *args|
      shell = args.last
      raise "unexpected file completion invocation" unless tool == bin/name && args == ["completion", "--shell", shell] && %w[bash zsh fish].include?(shell)
      output = shell == "fish" ? "#{name}.fish" : "#{name}-completion.#{shell}"
      Pathname(output).write(JSON.generate([tool.relative_path_from(prefix).to_s, *args]))
    end
    Utils.define_singleton_method(:popen_read) do |command|
      tool, subcommand, shell = command.split(" ")
      raise "unexpected direct completion" unless tool == (formula.bin/name).to_s && subcommand == "completion" &&
        %w[bash zsh fish].include?(shell) && command == [tool, subcommand, shell].join(" ")
      JSON.generate([{}, [Pathname(tool).relative_path_from(formula.prefix).to_s, subcommand, shell]])
    end
    Utils.define_singleton_method(:safe_popen_read) do |env, args:, **_options|
      tool, *argv = args
      env = {"SHELL" => env.fetch("SHELL"), "BUN_INSTALL" => "bin"} if ENV["BUN_INSTALL"] == formula.bin.to_s
      env = env.merge("HOME" => "buildpath") if ENV["HOME"] == stage.to_s
      JSON.generate([env, [Pathname(tool).relative_path_from(formula.prefix).to_s, *argv]])
    end
  end
  formula.install
  Cleaner.new(formula).clean if request["real_completions"] || request["record_commands"] || request["wrapper"]
  model["files"] = Dir.glob("**/*", File::FNM_DOTMATCH, base: formula.prefix).filter_map do |path|
    file = formula.prefix/path
    next if file.directory?
    if file.symlink?
      [path, {"symlink" => file.readlink.to_s}]
    elsif request["digest_files"]
      [path, {"sha256" => Digest::SHA256.file(file).hexdigest, "executable" => (file.stat.mode & 0111) != 0}]
    else
      [path, {"bytes" => File.read(file), "executable" => (file.stat.mode & 0111) != 0}]
    end
  end.to_h
  Array(request["mode_paths"]).each do |path|
    model.fetch("files").fetch(path)["mode"] = (formula.prefix/path).stat.mode & 0777
  end
end
formula.define_singleton_method(:etc) { Pathname("/opt/bru/etc") }
caveats = formula.caveats
model["caveats"] = caveats if caveats
puts JSON.generate(model)
