# Input is a single formula from a pinned tap. Run under resolve.sb.
require "json"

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

class Formula
  class Resource
    attr_reader :fields
    def initialize; @fields = {}; end
    def url(value); @fields["url"] = value; end
    def sha256(value); @fields["sha256"] = value; end
    def version(value); @fields["version"] = value; end
    def mirror(value); (@fields["mirrors"] ||= []) << value; end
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
    def url(value, using: nil)
      raise "unsupported download strategy" unless [nil, :nounzip].include?(using)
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
    def resource(name, type = nil, &definition)
      raise "invalid resource" unless name.is_a?(String) && definition && [nil, :test].include?(type)
      resources = fields["resources"] ||= {}
      raise "duplicate resource" if resources.key?(name)
      resource = Resource.new
      resource.instance_eval(&definition)
      raise "resource requires URL and SHA-256" unless resource.fields["url"].is_a?(String) &&
        /\A[0-9a-f]{64}\z/.match?(resource.fields["sha256"].to_s)
      resource.fields["test"] = true if type == :test
      resources[name] = resource.fields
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
    # This resolver targets macOS on arm64.
    def on_macos; yield; end
    def on_linux; end
    def on_arm; yield; end
    def on_intel; end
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
    def preserve_rpath; fields["preserve_rpath"] = true; end
    def uses_from_macos(value, since: nil)
      name, tags = value.is_a?(Hash) && value.size == 1 ? value.first : [value, []]
      tags = Array(tags)
      # The signed installer targets macOS 27+. Unknown bounds require review.
      known = %i[tiger leopard snow_leopard lion mountain_lion mavericks yosemite el_capitan
                 sierra high_sierra mojave catalina big_sur monterey ventura sonoma sequoia tahoe golden_gate]
      raise "unsupported system dependency" unless name.is_a?(String) && (tags - [:build, :test]).empty? &&
        (since.nil? || known.include?(since))
      (fields["system_dependencies"] ||= []) << {"name" => name, "tags" => tags, "bounds" => since ? {"since" => since} : {}}
    end
    def depends_on(value)
      case value
      when String
        fields["dependencies"] << value
      when :macos
        (fields["requirements"] ||= []) << "macos"
      when Hash
        if value.size == 1 && value.keys.first.is_a?(String)
          name, tags = value.first
          tags = Array(tags)
          raise "unsupported dependency tags" unless !tags.empty? && (tags - [:build, :test, :no_linkage]).empty?
          fields["dependencies"] << name if (tags & [:build, :test]).empty?
          (fields["tagged_dependencies"] ||= []) << {"name" => name, "tags" => tags}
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
    def write(text); @operations << {"write" => text, "to" => @path}; end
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
  attr_reader :operations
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
eval(STDIN.read.force_encoding("UTF-8"), TOPLEVEL_BINDING, ENV.fetch("IRNBRU_FORMULA_PATH") { "Formula/#{store.split('.').last}.rb" })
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
if !fields.key?("version")
  url = fields["url"].to_s
  # Prefer a version at the end of an archive basename, then a GitHub release tag.
  archive = %r{(?:[-/@]|/v)(\d+(?:\.\d+)+)(?:-src)?\.(?:tar\.(?:gz|bz2|xz)|tgz|zip)\z}.match(url)
  release = %r{\Ahttps://github\.com/[^/]+/[^/]+/releases/download/v?(\d+(?:\.\d+)+)/[^/?#]+\z}.match(url)
  fields["version"] = (archive || release)[1] if archive || release
end
package = klass.new(store)
fields["caveats"] = package.caveats if declared.include?(:caveats)
if ARGV == ["metadata"]
  puts JSON.generate(klass.fields)
else
  before = ENV.to_h
  package.install unless fields["bottle"]
  after = ENV.to_h
  changed = (before.keys | after.keys).select { |key| before[key] != after[key] }
  unless changed.empty? || (changed == ["BUN_INSTALL"] && after["BUN_INSTALL"] == "bin" &&
    package.operations.any? { |op| op.dig("env", "BUN_INSTALL") == "bin" })
    abort "unsupported install environment changes: #{changed.sort.join(', ')}"
  end
  puts JSON.generate(klass.fields.merge("operations" => package.operations))
end
