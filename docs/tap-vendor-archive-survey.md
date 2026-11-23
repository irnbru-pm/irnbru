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
