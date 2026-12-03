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

class Formula
  class << self
    attr_reader :definition
    def inherited(child)
      raise "multiple formula classes" if @definition
      @definition = child
    end
    def fields
      @fields ||= {"dependencies" => [], "conflicts" => []}
    end
    %i[desc homepage url sha256].each do |field|
      define_method(field) { |value| fields[field.to_s] = value }
    end
    def version(*args)
      return fields.fetch("version") if args.empty?
      raise "expected a single version" unless args.length == 1
      fields["version"] = args.first
    end
    def license(value)
      raise "unsupported license expression" unless value.is_a?(String)
      fields["license"] = value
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
    def head(*args, **options, &block); end
    def livecheck(&block); end
    def preserve_rpath; fields["preserve_rpath"] = true; end
    def depends_on(value)
      case value
      when String
        fields["dependencies"] << value
      when :macos
        (fields["requirements"] ||= []) << "macos"
      when Hash
        if value.keys == [:xcode] && value[:xcode].is_a?(String) && /\A\d+\.\d+\z/.match?(value[:xcode])
          (fields["requirements"] ||= []) << "xcode >= #{value[:xcode]}"
          return
        end
        if value == {xcode: ["8.0", :build]} && ENV["IRNBRU_BOTTLE_TAG"]
          (fields["requirements"] ||= []) << "build: xcode >= 8.0"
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
      return if ARGV.last == "metadata" && !ENV["IRNBRU_BOTTLE_TAG"]
      raise "bottle stanza requires a reviewed target" unless ENV["IRNBRU_BOTTLE_TAG"]
      bottle = Bottle.new
      bottle.instance_eval(&block)
      fields["bottle"] = bottle.selected
    end
    def test; end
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
  def generate_completions_from_executable(tool, *args)
    name = @store.split(".").last
    unless tool.is_a?(Destination) && ["bin/#{name}", "libexec/#{name}", "libexec/#{name}.app/Contents/MacOS/#{name}"].include?(tool.to_s) &&
           [["completion"], ["completions"], ["--generate-completion-script"]].include?(args)
      raise "install requires completion subprocess: #{tool} #{args.join(' ')}"
    end
    {"bash" => bash_completion/name, "zsh" => zsh_completion/"_#{name}",
     "fish" => fish_completion/"#{name}.fish"}.each do |shell, dest|
      env = {"SHELL" => shell}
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
abort "unsupported formula methods: #{unsupported.join(', ')}" unless unsupported.empty?
# Infer versions only for the unambiguous release-filename suffix we support.
fields = klass.fields
if !fields.key?("version") && (match = /-(\d+\.\d+\.\d+)\.zip\z/.match(fields["url"].to_s))
  fields["version"] = match[1]
elsif !fields.key?("version") && (match = /-(\d+\.\d+\.\d+)\.tar\.gz\z/.match(fields["url"].to_s))
  fields["version"] = match[1]
elsif !fields.key?("version") && (match = %r{\Ahttps://github\.com/[^/]+/[^/]+/releases/download/v?(\d+\.\d+\.\d+)/[^/?#]+\z}.match(fields["url"].to_s))
  fields["version"] = match[1]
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
