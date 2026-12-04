# Input is a single formula from a pinned tap. Run under resolve.sb.
require "json"
require "digest/sha2"
require "uri"

# URL version rules adapted from Homebrew/brew b8443ca5951c6e793802490f83ebfab3c45aa338.
# Keep rule order in sync with Library/Homebrew/version.rb. See LICENSE-Homebrew.
module TapVersion
  NUMERIC_WITH_OPTIONAL_DOTS = /(?:\d+(?:\.\d+)*)/.source.freeze
  NUMERIC_WITH_DOTS = /(?:\d+(?:\.\d+)+)/.source.freeze
  MINOR_OR_PATCH = /(?:\d+(?:\.\d+){1,2})/.source.freeze
  CONTENT_SUFFIX = /(?:[._-](?i:bin|dist|stable|src|sources?|final|full))/.source.freeze
  PRERELEASE_SUFFIX = /(?:[._-]?(?i:alpha|beta|pre|rc)\.?\d{,2})/.source.freeze
  RULES = [
    [:stem, /(?:^|[._-]?)v?(\d{4}-\d{2}-\d{2})/],
    [:url, %r{github\.com/.+/(?:zip|tar)ball/(?:v|\w+-)?((?:\d+[._-])+\d*)$}],
    [:url, %r{github\.com/.+/releases/download/(?:[rvV]_?)?(#{NUMERIC_WITH_DOTS})/}o],
    [:url, /[_-]([Rr]\d+[AaBb]\d*(?:-\d+)?)/],
    [:stem, /((?:\d+_)+\d+)$/, :underscores],
    [:stem, /[_-](#{NUMERIC_WITH_DOTS}-(?:p|P|rc|RC)?\d+)#{CONTENT_SUFFIX}?$/o],
    [:stem, /^v?(#{NUMERIC_WITH_DOTS}(?:-#{NUMERIC_WITH_OPTIONAL_DOTS})+)/o],
    [:url, /[-v](#{NUMERIC_WITH_OPTIONAL_DOTS})$/o],
    [:stem, /-(\d+-\d+)/],
    [:stem, /-(#{NUMERIC_WITH_OPTIONAL_DOTS})$/o],
    [:stem, /-(#{NUMERIC_WITH_OPTIONAL_DOTS}(?:.post\d+)?)$/o],
    [:stem, /-(#{NUMERIC_WITH_OPTIONAL_DOTS}(?:[abc]|rc|RC)\d*)$/o],
    [:stem, /-(#{NUMERIC_WITH_OPTIONAL_DOTS}-(?:alpha|beta|rc)\d*)$/o],
    [:stem, /-(#{MINOR_OR_PATCH})-w(?:in)?(?:32|64)$/o],
    [:stem, /\.(#{MINOR_OR_PATCH})\+opam$/o],
    [:stem, /[_-](#{MINOR_OR_PATCH}(?:-\d+)?)[._-](?:i[36]86|x86|x64(?:[_-](?:32|64))?)$/o],
    [:stem, /[-.vV]?(#{NUMERIC_WITH_DOTS}#{PRERELEASE_SUFFIX})/o],
    [:stem, /(#{NUMERIC_WITH_OPTIONAL_DOTS})$/o],
    [:stem, /[-vV](#{NUMERIC_WITH_DOTS}[abc]?)#{CONTENT_SUFFIX}$/o],
    [:stem, /-(#{NUMERIC_WITH_DOTS})-/o],
    [:stem, /_(#{NUMERIC_WITH_OPTIONAL_DOTS}[abc]?)\.orig$/o],
    [:stem, /-v?(\d[^-]+)/],
    [:stem, /_v?(\d[^_]+)/],
    [:url, %r{/(?:[rvV]_?)?(\d+\.\d+(?:\.\d+){,2})}],
    [:stem, /\.v(\d+[a-z]?)/],
    [:url, /[-.vV]?(#{NUMERIC_WITH_DOTS}#{PRERELEASE_SUFFIX}?)/o],
  ].freeze

  def self.detect(value)
    url = URI.decode_www_form_component(value)
    path = url.match?(%r{(?:sourceforge\.net|sf\.net)/.*/download$}) ? ::File.dirname(url) : url
    basename = ::File.basename(path)
    ext = basename[/\.(?:tar|cpio|pax)\.(?:gz|bz2|lz|xz|zst|Z)\z/]
    unless ext
      ext = if basename.match?(/\.[^a-zA-Z]+$/) || (basename.match?(/\b\d+\.\d+[^.]*\z/) && !basename.end_with?(".7z"))
        ""
      else
        ::File.extname(basename)
      end
    end
    stem = basename.delete_suffix(ext)
    RULES.each do |kind, regex, transform|
      match = regex.match(kind == :stem ? stem : url)
      next unless match && !match[1].empty?
      return transform == :underscores ? match[1].tr("_", ".") : match[1]
    end
    nil
  end
end

module OS
  def self.mac?; true; end
  def self.linux?; false; end
end
module Hardware
  module CPU
    def self.arm?; true; end
    def self.intel?; false; end
    def self.is_64_bit?; true; end
  end
end

# Resource declarations describe downloads. They never fetch or evaluate a build backend.
module Language
  module Python
    module Virtualenv
      def virtualenv_install_with_resources
        raise "install requires Python virtualenv build with resources" unless ENV["IRNBRU_DSL_SURVEY"] == "1"
        operations << {"build" => "virtualenv_install_with_resources"}
      end
    end
  end
end

# Platform blocks select declarations and caveat text for the current Apple
# Silicon host. Their bodies keep the DSL receiver and all its existing limits.
module TapPlatform
  RELEASES = {big_sur: 11, monterey: 12, ventura: 13, sonoma: 14,
              sequoia: 15, tahoe: 26, golden_gate: 27}.freeze

  def on_macos; yield; end
  def on_linux; skipped_platform_block; end
  def on_arm; yield; end
  def on_intel; skipped_platform_block; end

  private def skipped_platform_block; nil; end

  private def macos_matches?(release, bound)
    target = RELEASES.fetch(release)
    current = Integer(ENV.fetch("IRNBRU_MACOS_MAJOR"), 10)
    raise "unreviewed macOS release" unless RELEASES.value?(current)
    case bound
    when nil then current == target
    when :or_newer then current >= target
    when :or_older then current <= target
    else raise "unknown macOS version bound: #{bound.inspect}"
    end
  end

  RELEASES.each_key do |release|
    define_method("on_#{release}") do |bound = nil, &block|
      macos_matches?(release, bound) ? block.call : skipped_platform_block
    end
  end

  def on_system(linux, macos:)
    raise "unsupported on_system selector" unless linux == :linux && macos.is_a?(Symbol)
    release, _, bound = macos.to_s.partition(/_(?=or_)/)
    matches = macos_matches?(release.to_sym, bound.empty? ? nil : bound.to_sym)
    matches ? yield : skipped_platform_block
  end
end

class Formula
  extend TapPlatform
  include TapPlatform

  class Resource
    include TapPlatform
    private def skipped_platform_block
      @skipped_platform = true
      nil
    end
    def inactive_for_metadata?
      ARGV == ["metadata"] && @skipped_platform && !fields["url"] && !fields["file"]
    end
    attr_reader :fields
    def initialize; @fields = {}; end
    def url(value, **specs)
      raise "unsupported resource URL options" unless (specs.keys - [:tag, :branch, :revision]).empty?
      @fields["url"] = value
      @fields["url_specs"] = specs.transform_keys(&:to_s) unless specs.empty?
    end
    def sha256(value); @fields["sha256"] = value; end
    def livecheck(&block); end
    def version(value); @fields["version"] = value; end
    def mirror(value); (@fields["mirrors"] ||= []) << value; end
  end
  # Records declarative hooks for comparison. Nothing here invokes a hook or writes to disk.
  class PostInstallSteps
    attr_reader :steps
    def initialize
      @steps, @guards, @next_guard = [], [], 0
    end
    private def record(step)
      step["guards"] = @guards.dup unless @guards.empty?
      @steps << step
    end
    private def guarded(condition)
      @next_guard += 1
      @guards.push(condition.merge("id" => @next_guard.to_s))
      yield
    ensure
      @guards.pop
    end
    {if_path_exists: "if_exists", unless_path_exists: "unless_exists"}.each do |name, condition|
      define_method(name) do |path, base: nil, &block|
        guarded(path_spec(path, base).merge("condition" => condition), &block)
      end
    end
    [:macos, :linux].each do |platform|
      define_method("on_#{platform}") { |&block| guarded({"condition" => "on", "value" => platform}, &block) }
    end

    def path_spec(path, base)
      raise "unsupported post-install path" unless path.is_a?(String) && !path.empty?
      {"path" => path, "base" => base}.compact
    end

    [:mkdir_p, :touch].each do |action|
      define_method(action) { |path, base: nil| record({"type" => action, "path" => path_spec(path, base)}) }
    end
    def run(command, args: [], base: nil)
      step = {"type" => "run", "command" => path_spec(command, base)}
      step["args"] = args.map(&:to_s) unless args.empty?
      record(step)
    end
    def install_gzipped_executable(source, target, source_base: :prefix, target_base: :prefix)
      raise "unsupported implicit absolute path" if [source, target].any? { |p| p.start_with?("/", "~", "{{") }
      record({"type" => "install_gzipped_executable", "source" => path_spec(source, source_base),
                "target" => path_spec(target, target_base)})
    end
    {compile_gsettings_schemas: ["compile_gsettings_schemas", "share/glib-2.0/schemas"],
     update_gtk_icon_cache: ["gtk_update_icon_cache", "share/icons/hicolor"],
     update_gio_modules_cache: ["gio_querymodules", "lib/gio/modules"],
     update_mime_database: ["update_mime_database", "share/mime"],
     update_desktop_database: ["update_desktop_database", "share/applications"]}.each do |action, (type, path)|
      define_method(action) { record({"type" => type, "path" => path_spec(path, :homebrew_prefix)}) }
    end
    [:configure_gcc_runtime, :configure_glibc_runtime, :configure_clang_system, :configure_php].each do |action|
      define_method(action) { record({"type" => action}) }
    end
  end
  class CompilerFailure
    attr_reader :fields
    def initialize(spec)
      if spec.is_a?(Hash) && spec.keys == [:gcc]
        @fields = {"type" => "gcc", "version" => "#{spec[:gcc]}.999", "exact_major" => true}
      elsif spec.is_a?(Symbol)
        @fields = {"type" => spec.to_s, "version" => "9999", "exact_major" => false}
      else
        raise "unsupported compiler constraint"
      end
    end
    def version(value); @fields["version"] = value.to_s; end
    alias build version
    # Homebrew discards the explanatory cause after parsing it.
    def cause(_message); end
  end
  class PatchResource < Resource
    def file(path)
      raise "invalid patch file" unless path.is_a?(String) && !path.start_with?("/") &&
        path.split("/", -1).none? { |part| ["", ".", ".."].include?(part) }
      @fields["file"] = path
    end
    def type(value); @fields["type"] = value; end
    def resolves(*values); (@fields["resolves"] ||= []).concat(values); end
    def apply(*files); (@fields["apply"] ||= []).concat(files); end
  end
  class << self
    attr_reader :definition
    def inherited(child)
      raise "multiple formula classes" if @definition
      @definition = child
    end
    def fields
      @fields ||= {"dependencies" => [], "conflicts" => []}
    end
    %i[desc homepage sha256].each do |field|
      define_method(field) { |value| fields[field.to_s] = value }
    end
    def version(*args)
      return fields.fetch("version") if args.empty?
      raise "expected a single version" unless args.length == 1
      fields["version"] = args.first
    end
    def url(value, using: nil, **specs)
      raise "unsupported download strategy" unless [nil, :nounzip].include?(using)
      unless specs.empty?
        metadata_only!("source download options")
        raise "unsupported URL options" unless (specs.keys - [:tag, :revision, :branch]).empty?
        fields["url_specs"] = specs.transform_keys(&:to_s)
      end
      fields["url"] = value
      fields["using"] = using.to_s if using
    end
    def mirror(value); (fields["mirrors"] ||= []) << value; end
    def license(value)
      # Homebrew exposes SPDX strings, symbols and nested expression hashes.
      raise "unsupported license expression" unless [String, Symbol, Hash].any? { |type| value.is_a?(type) }
      fields["license"] = value
    end
    def revision(value)
      raise "invalid revision" unless value.is_a?(Integer) && value >= 0
      fields["revision"] = value unless value.zero?
    end
    def compatibility_version(value)
      raise "invalid compatibility version" unless value.is_a?(Integer) && value >= 0
      fields["compatibility_version"] = value
    end
    def metadata_only!(feature)
      raise "#{feature} requires review for installation" unless ARGV == ["metadata"]
    end
    def link_overwrite(*paths)
      metadata_only!("link_overwrite")
      (fields["link_overwrite"] ||= []).concat(paths.flatten)
      fields["link_overwrite"].uniq!
      fields["link_overwrite"].sort!
    end
    def keg_only(reason, explanation = "")
      metadata_only!("keg_only")
      fields["keg_only"] = {"reason" => reason.is_a?(Symbol) ? reason.inspect : reason, "explanation" => explanation}
    end
    def deprecate!(date:, because:, replacement_formula: nil, replacement_cask: nil)
      metadata_only!("deprecated release")
      fields["deprecate"] = {"date" => date, "reason" => because, "replacement_formula" => replacement_formula, "replacement_cask" => replacement_cask}
    end
    def disable!(date:, because:, replacement_formula: nil, replacement_cask: nil)
      metadata_only!("disabled release")
      fields["disable"] = {"date" => date, "reason" => because, "replacement_formula" => replacement_formula, "replacement_cask" => replacement_cask}
    end
    def pypi_packages(package_name: nil, extra_packages: [], exclude_packages: [], dependencies: [])
      fields["pypi_packages"] = {"package_name" => package_name, "extra_packages" => Array(extra_packages),
        "exclude_packages" => Array(exclude_packages), "dependencies" => Array(dependencies)}
    end
    def patch(strip = :p1, source = nil, &definition)
      metadata_only!("patch")
      if strip == :DATA
        source, strip = :DATA, :p1
      elsif strip.is_a?(String)
        source, strip = strip, :p1
      end
      raise "unsupported patch strip" unless /\Ap[0-9]+\z/.match?(strip.to_s)
      patch = {"strip" => strip}
      if definition && !source
        spec = PatchResource.new
        spec.instance_eval(&definition)
        return if spec.inactive_for_metadata?
        if spec.fields["file"]
          raise "local patch has external download options" unless (spec.fields.keys - %w[file type resolves]).empty?
          patch["local"] = spec.fields
        else
          raise "patch requires URL and checksum" unless spec.fields["url"] && spec.fields["sha256"]
          patch["resource"] = spec.fields
        end
      elsif source == :DATA
        patch["data"] = true
      elsif source.is_a?(String)
        patch["inline_sha256"] = Digest::SHA256.hexdigest(source)
      else
        raise "unsupported patch declaration"
      end
      (fields["patches"] ||= []) << patch
    end
    def resource(name, type = nil, &definition)
      raise "invalid resource" unless name.is_a?(String) && definition && [nil, :test].include?(type)
      raise "duplicate resource" if fields.fetch("resources", {}).key?(name)
      resource = Resource.new
      resource.instance_eval(&definition)
      return if resource.inactive_for_metadata?
      hashed = /\A[0-9a-f]{64}\z/.match?(resource.fields["sha256"].to_s)
      unless resource.fields["url"].is_a?(String) && hashed
        metadata_only!("resource without an archive checksum")
        raise "missing resource URL" unless resource.fields["url"].is_a?(String)
      end
      resource.fields["test"] = true if type == :test
      (fields["resources"] ||= {})[name] = resource.fields
    end
    NETWORK_PHASES = [:build, :test, :postinstall].freeze
    def allow_network_access!(phases = [])
      selected = Array(phases)
      raise "unsupported network phase" unless (selected - NETWORK_PHASES).empty?
      set_denied_phases(selected.empty? ? [] : NETWORK_PHASES - selected)
    end
    def deny_network_access!(phases = [])
      selected = Array(phases)
      raise "unsupported network phase" unless (selected - NETWORK_PHASES).empty?
      denied = Array(fields["offline_phases"]).map(&:to_sym)
      set_denied_phases(selected.empty? ? NETWORK_PHASES : denied | selected)
    end
    def set_denied_phases(denied)
      if denied.empty?
        fields.delete("offline_phases")
      else
        fields["offline_phases"] = NETWORK_PHASES.select { |p| denied.include?(p) }.map(&:to_s)
      end
    end
    def conflicts_with(name, because: nil)
      raise "invalid conflict" unless name.is_a?(String) && (because.nil? || because.is_a?(String))
      fields["conflicts"] << name
    end
    def version_scheme(value)
      raise "invalid version scheme" unless value.is_a?(Integer) && value >= 0
      fields["version_scheme"] = value
    end
    # Only stable release installs are modeled.
    def stable(&block); class_eval(&block); end
    def head(*args, **options, &block); end
    def livecheck(&block); end
    def no_autobump!(because:); fields["no_autobump"] = because; end
    def preserve_rpath; fields["preserve_rpath"] = true; end
    def uses_from_macos(value = nil, since: nil, **dependencies)
      # Ruby 3+ passes an unbraced "name" => :build as a keyword argument.
      unless dependencies.empty?
        raise "invalid system dependency arguments" unless value.nil?
        value = dependencies
      end
      name, tags = value.is_a?(Hash) && value.size == 1 ? value.first : [value, []]
      tags = Array(tags)
      # The signed installer targets macOS 27+. Unknown bounds require review.
      known = %i[tiger leopard snow_leopard lion mountain_lion mavericks yosemite el_capitan
                 sierra high_sierra mojave catalina big_sur monterey ventura sonoma sequoia tahoe golden_gate]
      raise "unsupported system dependency" unless name.is_a?(String) && (tags - [:build, :test]).empty? &&
        (since.nil? || known.include?(since))
      (fields["system_dependencies"] ||= []) << {"name" => name, "tags" => tags, "bounds" => since ? {"since" => since} : {}}
    end
    def post_install_steps(&block)
      metadata_only!("post-install steps")
      raise "expected post-install block" unless block
      recorder = PostInstallSteps.new
      recorder.instance_eval(&block)
      (fields["post_install_steps"] ||= []).concat(recorder.steps)
    end
    def fails_with(spec, &block)
      metadata_only!("compiler constraint")
      constraint = CompilerFailure.new(spec)
      constraint.instance_eval(&block) if block
      (fields["compiler_failures"] ||= []) << constraint.fields
    end
    def depends_on(value)
      case value
      when String
        fields["dependencies"] << value
      when :macos
        (fields["requirements"] ||= []) << "macos"
      when :linux
        metadata_only!("Linux requirement")
        (fields["requirements"] ||= []) << "linux"
      when Hash
        if value.size == 1 && value.keys.first.is_a?(String)
          name, tags = value.first
          tags = Array(tags)
          raise "unsupported dependency tags" unless !tags.empty? && (tags - [:build, :test, :no_linkage]).empty?
          fields["dependencies"] << name if (tags & [:build, :test]).empty?
          (fields["tagged_dependencies"] ||= []) << {"name" => name, "tags" => tags}
          return
        end
        if value.keys == [:arch] && [:arm64, :arm, :intel, :x86_64, :ppc].include?(value[:arch])
          metadata_only!("architecture requirement")
          (fields["requirements"] ||= []) << "arch: #{value[:arch]}"
          return
        end
        if value == {xcode: :build}
          (fields["requirements"] ||= []) << "build: xcode"
          return
        end
        if value.keys == [:xcode] && value[:xcode].is_a?(String) && /\A\d+\.\d+\z/.match?(value[:xcode])
          (fields["requirements"] ||= []) << "xcode >= #{value[:xcode]}"
          return
        end
        if value.keys == [:xcode] && value[:xcode].is_a?(Array) && value[:xcode].length == 2 &&
           value[:xcode].last == :build && /\A\d+(?:\.\d+)*\z/.match?(value[:xcode].first.to_s)
          (fields["requirements"] ||= []) << "build: xcode >= #{value[:xcode].first}"
          return
        end
        unless value.keys == [:macos] && value[:macos].is_a?(Symbol)
          raise "unsupported dependency: #{value.inspect}"
        end
        (fields["requirements"] ||= []) << "macos >= #{value[:macos]}"
      else
        raise "unsupported dependency: #{value.inspect}"
      end
    end
    def service(&block)
      raise "expected service block" unless block
      fields["service_declared"] = true
    end
    def bottle(&block)
      if ARGV == ["metadata"] && !ENV["IRNBRU_BOTTLE_TAG"]
        spec = BottleMetadata.new
        spec.instance_eval(&block)
        fields["bottle_metadata"] = spec.fields
        return
      end
      raise "bottle stanza requires a reviewed target" unless ENV["IRNBRU_BOTTLE_TAG"]
      bottle = Bottle.new
      bottle.instance_eval(&block)
      fields["bottle"] = bottle.selected
    end
    def test; end
  end

  # Compare the full declaration during metadata surveys. Selected downloads
  # continue to require their own signed URL, target and content digest.
  class BottleMetadata
    attr_reader :fields
    def initialize; @fields = {"files" => {}, "rebuild" => 0}; end
    def root_url(url); @fields["root_url"] = url; end
    def rebuild(value)
      raise "invalid bottle rebuild" unless value.is_a?(Integer) && value >= 0
      @fields["rebuild"] = value
    end
    def digest(value)
      raise "invalid bottle checksum" unless value.is_a?(String) && /\A[0-9a-fA-F]{64}\z/.match?(value)
      value.downcase
    end
    def manifest_sha256(value); @fields["manifest_sha256"] = digest(value); end
    def sha256(cellar: nil, manifest_sha256: nil, **tags)
      raise "expected one bottle tag" unless tags.size == 1
      tag, checksum = tags.first
      file = {"sha256" => digest(checksum)}
      file["cellar"] = cellar if cellar
      file["manifest_sha256"] = digest(manifest_sha256) if manifest_sha256
      raise "duplicate bottle tag" if @fields["files"].key?(tag)
      @fields["files"][tag] = file
    end
  end
  class Bottle
    def root_url(url); @root = url; end
    def sha256(**tags)
      tag = ENV.fetch("IRNBRU_BOTTLE_TAG")
      @digest = tags.fetch(tag.to_sym) if tags.key?(tag.to_sym)
    end
    def selected
      raise "missing reviewed bottle" unless @root && @digest
      {"root_url" => @root, "sha256" => @digest, "tag" => ENV.fetch("IRNBRU_BOTTLE_TAG")}
    end
  end
  # Dir["*"] represents the unpacked archive, which is unavailable during review.
  def self.archive_members
    JSON.parse(ENV.fetch("IRNBRU_ARCHIVE_MEMBERS"))
  end
  module File
    def self.basename(path); ::File.basename(path); end
    def self.exist?(leaf); Formula.archive_members.include?(leaf); end
  end
  module Dir
    BinGlob = Struct.new(:names)
    VISIBLE_CHILDREN = Object.new.freeze
    def self.[](pattern)
      if match = %r{\Abin/\{([a-zA-Z0-9_.-]+(?:,[a-zA-Z0-9_.-]+)+)\}\z}.match(pattern)
        return BinGlob.new(match[1].split(","))
      end
      if /\A[A-Za-z0-9_-]+-\*\z/.match?(pattern)
        return Formula.archive_members.select { |member| !member.include?("/") && ::File.fnmatch?(pattern, member) }.sort
      end
      if pattern == "*.bundle"
        return Formula.archive_members.map { |path| path.split("/").first }.uniq.grep(/\.bundle\z/).sort
      end
      raise "unsupported archive glob" unless pattern == "*"
      VISIBLE_CHILDREN
    end
  end

  module Utils
    Output = Struct.new(:operation, :destination)
    def self.during_install(package)
      @package = package
      yield
      raise "unused completion subprocess output" if package.operations.any? { |op| op.key?("run") && !op.key?("to") }
    ensure
      @package = nil
    end
    def self.popen_read(command, &block)
      name = @package && @package.store.split(".").last
      match = /\Abin\/([A-Za-z0-9_+-]+) completion (bash|zsh|fish)\z/.match(command) if command.is_a?(String)
      raise "unsupported popen_read command" unless match && !block && match[1] == name && (@package.bin/name).exist?
      shell = match[2]
      destinations = {"bash" => @package.bash_completion/name, "zsh" => @package.zsh_completion/"_#{name}",
                      "fish" => @package.fish_completion/"#{name}.fish"}
      op = {"run" => "bin/#{name}", "args" => ["completion", shell], "env" => {}}
      @package.operations << op
      Output.new(op, destinations.fetch(shell).to_s)
    end
  end

  # Virtual destinations record a plan. Only the trusted preparer opens files.
  class Destination
    def initialize(path, operations)
      @path, @operations = path, operations
    end
    def to_s; @path; end
    def exist?
      @operations.any? do |op|
        op["to"] == @path || (op["copy_tree"] == "*" && @path.start_with?(op["to"] + "/") &&
          Formula.archive_members.include?(@path.delete_prefix(op["to"] + "/")))
      end
    end
    def install_symlink(source)
      raise "unsupported executable symlink" unless @path == "bin" && source.is_a?(Destination) &&
        %r{\Alibexec/[a-zA-Z0-9_-]+\z}.match?(source.to_s) && source.exist?
      @operations << {"symlink" => "../#{source}", "to" => "bin/#{File.basename(source.to_s)}"}
    end
    def /(leaf); Destination.new("#{@path}/#{leaf}", @operations); end
    def install(*sources)
      raise "empty install" if sources.empty?
      sources.each { |source| install_one(source) }
    end
    def install_one(source)
      if source.equal?(Dir::VISIBLE_CHILDREN)
        raise "unsupported tree destination" unless ["", "libexec"].include?(@path)
        @operations << {"copy_tree" => "*", "to" => @path}
        return
      end
      files = source.is_a?(Hash) ? source : {source => File.basename(source)}
      files.each do |from, to|
        raise "unsupported archive copy" unless from.is_a?(String) && to.is_a?(String)
        @operations << {"copy" => from, "to" => (@path.empty? ? to : "#{@path}/#{to}")}
      end
    end
    def chmod(mode)
      raise "unsupported mode change" unless [0444, 0555, 0644, 0755].include?(mode) && exist?
      @operations << {"chmod" => mode, "to" => @path}
    end
    def write_exec_script(target)
      raise "unsupported wrapper" unless @path == "bin"
      target = target.to_s
      @operations << {"wrapper" => target, "to" => "bin/#{File.basename(target)}"}
    end
    def write(text)
      if text.is_a?(Utils::Output)
        op = text.operation
        raise "unexpected completion output destination" unless text.destination == @path && !op.key?("to") &&
          @operations.any? { |entry| entry.equal?(op) }
        op["to"] = @path
      else
        raise "unsupported file contents" unless text.is_a?(String)
        @operations << {"write" => text, "to" => @path}
      end
    end
  end
  def rm(glob)
    raise "unsupported removal" unless glob.is_a?(Dir::BinGlob) && operations.all? { |op| op.key?("copy") } &&
      glob.names.none? { |leaf| (bin/leaf).exist? }
  end
  def system(tool, *args)
    name = @store.split(".").last
    shell = args.last
    unless tool.is_a?(Destination) && tool.to_s == "bin/#{name}" && tool.exist? &&
           args == ["completion", "--shell", shell] && %w[bash zsh fish].include?(shell)
      raise "install requires subprocess: #{tool} #{args.inspect}"
    end
    output = shell == "fish" ? "#{name}.fish" : "#{name}-completion.#{shell}"
    operations << {"file_command" => tool.to_s, "args" => args, "to" => output}
  end
  BUILD_DIRECTORY = Object.new.freeze
  def buildpath; BUILD_DIRECTORY; end
  def with_env(values)
    raise "unsupported build environment" unless values == {HOME: BUILD_DIRECTORY}
    previous = @build_home
    @build_home = true
    begin
      yield
    ensure
      @build_home = previous
    end
  end
  def generate_completions_from_executable(tool, *args, shells: [:bash, :zsh, :fish])
    unless shells.is_a?(Array) && !shells.empty? && shells.uniq == shells && (shells - [:bash, :zsh, :fish]).empty?
      raise "unsupported completion shells"
    end
    name = @store.split(".").last
    unless tool.is_a?(Destination) && ["bin/#{name}", "libexec/#{name}", "libexec/#{name}.app/Contents/MacOS/#{name}"].include?(tool.to_s) &&
           [["completion"], ["completions"], ["--generate-completion-script"]].include?(args)
      raise "install requires completion subprocess: #{tool} #{args.join(' ')}"
    end
    {"bash" => bash_completion/name, "zsh" => zsh_completion/"_#{name}",
     "fish" => fish_completion/"#{name}.fish"}.each do |shell, dest|
      next unless shells.include?(shell.to_sym)
      env = {"SHELL" => shell}
      env["HOME"] = "buildpath" if @build_home
      if ENV.key?("BUN_INSTALL")
        raise "unsupported completion environment" unless ENV["BUN_INSTALL"] == "bin"
        env["BUN_INSTALL"] = "bin"
      end
      operations << {"run" => tool.to_s, "args" => args + [shell], "env" => env, "to" => dest.to_s}
    end
  end
  attr_reader :operations, :store
  def initialize(store); @store, @operations = store, []; end
  StableBuild = Struct.new(:head?)
  Tap = Struct.new(:full_name)
  def build; StableBuild.new(false); end
  def tap; Tap.new(ENV.fetch("IRNBRU_TAP")); end
  def opt_bin; "/opt/bru/opt/#{@store}/bin"; end
  def etc; "/opt/bru/etc"; end
  def prefix; Destination.new("", operations); end
  def libexec; Destination.new("libexec", operations); end
  def bin; Destination.new("bin", operations); end
  def bash_completion; Destination.new("etc/bash_completion.d", operations); end
  def zsh_completion; Destination.new("share/zsh/site-functions", operations); end
  def fish_completion; Destination.new("share/fish/vendor_completions.d", operations); end
end

store = ARGV.shift or abort "missing formula identity"
source = STDIN.read.force_encoding("UTF-8")
eval(source, TOPLEVEL_BINDING, ENV.fetch("IRNBRU_FORMULA_PATH") { "Formula/#{store.split('.').last}.rb" })
klass = Formula.definition or abort "missing formula"
declared = klass.instance_methods(false) + klass.private_instance_methods(false)
unsupported = declared - [:initialize, :install, :caveats, :test]
unless unsupported.empty?
  if ARGV == ["metadata"]
    klass.fields["other_methods"] = unsupported.map(&:to_s).sort
  else
    abort "unsupported formula methods: #{unsupported.join(', ')}"
  end
end
fields = klass.fields
Array(fields["patches"]).each do |patch|
  next unless patch.delete("data")
  _, data = source.split(/^__END__\r?\n/, 2)
  abort "missing embedded patch" unless data
  patch["data_sha256"] = Digest::SHA256.hexdigest(data)
end
if !fields.key?("version")
  detected = TapVersion.detect(fields.dig("url_specs", "tag") || fields["url"].to_s)
  fields["version"] = detected if detected
end
(fields["resources"] || {}).each_value do |resource|
  resource["version"] ||= TapVersion.detect(resource.dig("url_specs", "tag") || resource["url"]) || fields["version"]
end
package = klass.new(store)
if declared.include?(:caveats)
  caveats = package.caveats
  fields["caveats"] = caveats if caveats
end
if ARGV == ["metadata"]
  puts JSON.generate(klass.fields)
else
  before = ENV.to_h
  Formula::Utils.during_install(package) { package.install } unless fields["bottle"]
  after = ENV.to_h
  changed = (before.keys | after.keys).select { |key| before[key] != after[key] }
  unless changed.empty? || (changed == ["BUN_INSTALL"] && after["BUN_INSTALL"] == "bin" &&
    package.operations.any? { |op| op.dig("env", "BUN_INSTALL") == "bin" })
    abort "unsupported install environment changes: #{changed.sort.join(', ')}"
  end
  puts JSON.generate(klass.fields.merge("operations" => package.operations))
end
