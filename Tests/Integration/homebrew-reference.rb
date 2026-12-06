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
Dir.chdir(work)
abort "cannot confine Homebrew reference" unless Seatbelt.sandbox_init(profile, 0, nil).zero?
formula = Formulary.from_contents(name, work/request.fetch("formula_path", "#{name}.rb"), source)
model = {"sha256" => formula.stable.checksum.to_s}
formula.define_singleton_method(:prefix) { work/"keg" }
formula.define_singleton_method(:opt_prefix) { Pathname("/opt/bru/opt")/request.fetch("opt_store") }
stage = work/"archive"
formula.define_singleton_method(:buildpath) { stage }
[formula.bash_completion, formula.zsh_completion, formula.fish_completion].each(&:mkpath)
Dir.chdir(stage) { formula.install }
model["files"] = Dir.glob("**/*", base: formula.prefix).filter_map do |path|
  file = formula.prefix/path
  [path, {"sha256" => Digest::SHA256.file(file).hexdigest, "executable" => file.executable?}] if file.file?
end.to_h
puts JSON.generate(model)
