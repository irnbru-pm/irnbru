# Vendor archive install methods on Apple Silicon

Reviewed the same 380 [pinned recipes](tap-parser-survey-2026-11-23.tsv) as the November 23 bottle survey. Counts describe the macOS arm64 install method and declared archive. They include versioned formulae and exclude Rosetta, source builds, lifecycle hooks and recipes that require evaluating a separate Ruby metadata provider. A formula's test block and optional service definition do not run during installation. Dependency resolution, artifact availability, archive layout and runtime behavior were not tested.

| Increment | Additional recipes | Total | Total among 75 names without an `@` version suffix |
|---|---:|---:|---:|
| Copy archive members into the keg, including directory contents and renamed files | 27 | 27 | 19 |
| Write supplied completion text with a known installation path substituted | 20 | 47 | 39 |
| Generate Homebrew-style exec wrappers for matching files in the staged SDK | 88 | 135 | 41 |

## Candidate recipes

- **HashiCorp (32).** Twelve simple copies are consul-dataplane, consul-esm, consul-template, copywrite, envconsul, hcdiag, levant, sentinel, terraform-ls, tfstacks, vault-radar and vlt. Twenty other recipes, including terraform, packer, nomad and vault, also write Bash, Zsh and Fish completion files. Their shell code is file content during installation. The two exclusions are enos, which executes the binary to generate completions, and vagrant, whose formula targets Linux x86-64.
- **AWS (8).** codecatalyst-runner-cli, eks-anywhere and its five versioned recipes copy a binary. eksdemo also copies and renames supplied completions. eksdemo depends on weaveworks/tap/eksctl. Several additional AWS recipes have simple install bodies but obtain artifact identity or filenames from a Ruby ConfigProvider and separate JSON. They are outside the count.
- **MongoDB (6).** mongodb-database-tools, mongodb-csfle, mongodb-mongocryptd and its 7.0, 8.0 and 8.3 recipes copy the extracted tree. The 7.0 and 8.0 arm64 URLs name a crypt_shared archive while the formula test expects mongocryptd. Inspect those payloads before claiming runtime support. Eight server recipes require post_install. The standalone community shell archive is Intel-only.
- **Railway (1).** The sampled railway recipe copies one binary.
- **Dart (88 additional with wrappers).** The SDK is copied to libexec, dart is symlinked into bin and the recipe uses write_exec_script for matching tools. Implementing that helper requires selecting files inside the extracted SDK and writing launchers. Fifteen other Dart recipes lack a native macOS arm64 archive in the regular install path.

## Other limits

All 172 Bun recipes, all eleven Flux CLI recipes and the sampled Stripe recipe execute the installed tool to generate completions. Flux's remaining gotk recipe supplies an Intel Mac binary. Heroku edits its bundled launcher with inreplace before installing the tree and links. The osx-cross recipes build from source on the archive path and belong in the separate bottle analysis.

Of the 47 copy/template candidates, the inherited parser returned a source URL for ten. Six of those ten returned version 0. Four returned both an archive URL and a nonzero version: copywrite, codecatalyst-runner-cli, eksdemo and railway. No end-to-end installation is implied by those fields.

## Shipping DSL sample, December 3

Run `Scripts/check-tap-dsl --suite taps` on Apple Silicon. The daily `--suite all` includes the same selection. Each link below pins the formula that was checked. The checker compares modeled metadata and installed files with Homebrew using a stand-in binary for simple copies. The install behavior column comes from reading the recipe, including code after its first rejection. At the time of the survey only Terraform had a production install path. Packer and terraform-ls have since been enrolled, and Packer’s completion paths now match Homebrew.

| Formula | DSL result | Install behavior on macOS arm64 |
|---|---|---|
| [hashicorp/tap/terraform-ls](https://github.com/hashicorp/homebrew-tap/blob/2ff7b5689710d69253c25f3a8d81abf68e37ec7f/Formula/terraform-ls.rb) | Match | Copies one binary. |
| [hashicorp/tap/packer](https://github.com/hashicorp/homebrew-tap/blob/2ff7b5689710d69253c25f3a8d81abf68e37ec7f/Formula/packer.rb) | Drift in all three completion files | Copies one binary and writes static completions. IrnBru expands opt_bin to Terraform’s directory. |
| [railwayapp/railway/railway](https://github.com/railwayapp/homebrew-railway/blob/7cc7a28971ef33b043bb8105cf5a63c721e0d969/railway.rb) | Unsupported on_macos | Copies one binary from a tar.gz on arm64. |
| [aws/tap/eksdemo](https://github.com/aws/homebrew-tap/blob/3072b7a2daaac962100928cbd17cab166c668fe6/Formula/eksdemo.rb) | Unsupported license | Copies the binary and supplied completions, including two renames. Depends on weaveworks/tap/eksctl. |
| [aws/tap/ec2-instance-selector](https://github.com/aws/homebrew-tap/blob/3072b7a2daaac962100928cbd17cab166c668fe6/Formula/ec2-instance-selector.rb) | Missing require_relative provider | Copies one binary. The tap-local provider supplies its name, version, URL components and digest. |
| [mongodb/brew/mongodb-database-tools](https://github.com/mongodb/homebrew-brew/blob/4e444dc0996df74808e8e4b61c475c25bb673a24/Formula/mongodb-database-tools.rb) | Unsupported prefix | Copies the extracted tree with a glob. |
| [dart-lang/dart/dart](https://github.com/dart-lang/homebrew-dart/blob/47abf1913597410b8d4dc083fb7664bf5ed377a8/Formula/dart.rb) | Unsupported head | Copies the SDK into libexec, symlinks dart and emits wrappers for executable files. |
| [hashicorp/tap/enos](https://github.com/hashicorp/homebrew-tap/blob/2ff7b5689710d69253c25f3a8d81abf68e37ec7f/Formula/enos.rb) | Unsupported completion generator | Invokes the binary to generate completions. |
| [oven-sh/bun/bun](https://github.com/oven-sh/homebrew-bun/blob/4225f9924d9c92085e77034362f3b7216b56760d/Formula/bun.rb) | Unsupported license | Sets BUN_INSTALL and invokes Bun to generate completions. |
| [stripe/stripe-cli/stripe](https://github.com/stripe/homebrew-stripe-cli/blob/d64ee1e66ae91ad9da6a551ca6fa69de0330689c/stripe.rb) | Ruby source encoding error | A heart in the caveats triggers US-ASCII decoding. The install method invokes Stripe three times to generate completions. |
| [mongodb/brew/mongodb-community](https://github.com/mongodb/homebrew-brew/blob/4e444dc0996df74808e8e4b61c475c25bb673a24/Formula/mongodb-community.rb) | Unsupported option | Edits a plist, copies files and creates a symlink. Its post_install creates data and log directories and conditionally writes mongod.conf. |

### Follow-up on platform blocks and supplied files

The Apple Silicon resolver now evaluates the matching `on_macos` and `on_arm`
blocks and records string licenses. The checker compares the selected release and
license with Homebrew and verifies copies and renames against known archive
layouts. AWS CodeCatalyst Runner 0.4.17 is enrolled for installation. Its
formula name is `codecatalyst-runner-cli` and its published command is `ccr`.
[Upstream recipe](https://github.com/aws/homebrew-tap/blob/3072b7a2daaac962100928cbd17cab166c668fe6/Formula/codecatalyst-runner-cli.rb)

Railway and AWS eksdemo now match Homebrew in the DSL checker. The production
Railway command belongs to the existing IrnBru Isotope. Enrolling eksdemo would
also require resolving its `weaveworks/tap/eksctl` dependency and publishing
its supplied completion files. On Apple Silicon the dependency runs its own
binary twice via `Utils.popen_read` to generate Bash and Zsh completions.
It is now checked separately. [Pinned eksctl install method](https://github.com/weaveworks/homebrew-tap/blob/15a93d41e3cc64654e1413f5f6143e6f4d61bde5/Formula/eksctl.rb#L34-L44)

The other seven rejected recipes cover
EC2 Instance Selector, Dart, Enos, MongoDB Community, MongoDB Database Tools,
Bun and Stripe.

### MongoDB Database Tools

The pinned 100.16.1 arm64 ZIP has one wrapper directory. Its `prefix.install Dir["*"]`
copies the eight executables under `bin` and five visible top-level files, including
the CycloneDX and SARIF reports. Ruby’s wildcard excludes the top-level AppleDouble
files. The checker runs Homebrew with separate source and keg directories and compares
the copied files and executable bits. The installation test exercises all eight
public commands with `--version` using the worker’s real output.
[Pinned formula](https://github.com/mongodb/homebrew-brew/blob/4e444dc0996df74808e8e4b61c475c25bb673a24/Formula/mongodb-database-tools.rb)

### Tart and Cirrus Labs

The daily checker discovers all formulae under `Formula/` in `openai/tools` and
all root-level formulae in `cirruslabs/cli`. Before shared completion support, the DSL
matched eight of thirteen upstream recipes on Apple Silicon.

| Tap | Matched Homebrew’s install method and modeled metadata | Rejected |
|---|---|---|
| openai/tools | softnet, tart, tart-guest-agent | orchard, tunnel-client |
| cirruslabs/cli | chacha, gitlab-tart-executor, omni-cache, otelcol-contrib, setup-info-generator | cirrus, mtell, sshpass |

Softnet and the guest agent are enrolled. Both release archives include a
binary, LICENSE and README.md; each install method selects just the binary.
`gitlab-tart-executor` matches in isolation but depends on Tart. For Tart and Orchard, the daily checker records the environment and argv that Homebrew
passes to each shell invocation and checks where it writes stdout. The signed
worker integration test runs the real release executable and compares all three
files byte for byte with Homebrew. Tart also installs Softnet and retains the
signed app bundle in its private libexec directory. Orchard uses the single-binary tarball installer and runs its
`completion` subcommand. Tunnel-client uses the same subprocess runner after copying three selected ZIP members into libexec and writing its public launcher. Cirrus and mtell also generate completions; sshpass builds from source. [OpenAI tap snapshot](https://github.com/openai/homebrew-tools/tree/759ebc58d02ea86a07763335ff1a800ebf4411f6/Formula) · [Cirrus Labs snapshot and tap migrations](https://github.com/cirruslabs/homebrew-cli/tree/2ff5eda824175c48ae0057f764ca38d8ed72dc84)

Run `Tests/Integration/test-tart-tap.py /path/to/IrnBru.app` against a signed
build to compare actual release files with Homebrew, execute the published
commands and exercise removal in a disposable prefix. Set
`IRNBRU_TART_GUEST_PREVIOUS` to a worker output directory prepared with the
0.14.1 recipe to also test upgrade from that tap revision. The historical
upgrade check used [the 0.14.1 pin](https://github.com/openai/homebrew-tools/blob/71cfe3968a917aff0d7fdf0a706c5c099d69a13f/Formula/tart-guest-agent.rb).
