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
    %i[desc homepage version url sha256].each do |field|
      define_method(field) { |value| fields[field.to_s] = value }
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
    def conflicts_with(name); fields["conflicts"] << name; end
    def depends_on(name); fields["dependencies"] << name; end
    def test; end
  end

  # Dir["*"] represents the unpacked archive, which is unavailable during review.
  module Dir
    VISIBLE_CHILDREN = Object.new.freeze
    def self.[](pattern)
      raise "unsupported archive glob" unless pattern == "*"
      VISIBLE_CHILDREN
    end
  end

  # Virtual destinations record a plan. Only the trusted preparer opens files.
  class Destination
    def initialize(path, operations)
      @path, @operations = path, operations
    end
    def /(leaf); Destination.new("#{@path}/#{leaf}", @operations); end
    def install(source)
      if source.equal?(Dir::VISIBLE_CHILDREN)
        raise "unsupported tree destination" unless @path.empty?
        @operations << {"copy_tree" => "*", "to" => ""}
        return
      end
      files = source.is_a?(Hash) ? source : {source => File.basename(source)}
      files.each do |from, to|
        raise "unsupported archive copy" unless from.is_a?(String) && to.is_a?(String)
        @operations << {"copy" => from, "to" => (@path.empty? ? to : "#{@path}/#{to}")}
      end
    end
    def write(text); @operations << {"write" => text, "to" => @path}; end
  end
  attr_reader :operations
  def initialize(store); @store, @operations = store, []; end
  def opt_bin; "/opt/bru/opt/#{@store}/bin"; end
  def prefix; Destination.new("", operations); end
  def bin; Destination.new("bin", operations); end
  def bash_completion; Destination.new("etc/bash_completion.d", operations); end
  def zsh_completion; Destination.new("share/zsh/site-functions", operations); end
  def fish_completion; Destination.new("share/fish/vendor_completions.d", operations); end
end

store = ARGV.shift or abort "missing formula identity"
eval(STDIN.read.force_encoding("UTF-8"), TOPLEVEL_BINDING, ENV.fetch("IRNBRU_FORMULA_PATH") { "Formula/#{store.split('.').last}.rb" })
klass = Formula.definition or abort "missing formula"
unsupported = klass.instance_methods(false) - [:install]
abort "unsupported formula methods: #{unsupported.join(', ')}" unless unsupported.empty?
# Infer versions only for the unambiguous release-filename suffix we support.
fields = klass.fields
if !fields.key?("version") && (match = /-(\d+\.\d+\.\d+)\.zip\z/.match(fields["url"].to_s))
  fields["version"] = match[1]
end
package = klass.new(store)
if ARGV == ["metadata"]
  puts JSON.generate(klass.fields)
else
  package.install
  puts JSON.generate(klass.fields.merge("operations" => package.operations))
end
