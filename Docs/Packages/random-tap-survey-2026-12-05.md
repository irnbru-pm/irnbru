# Third-party formula installation survey

On December 5, 2026, this Apple Silicon Mac used the [annual Homebrew install-on-request snapshot](https://formulae.brew.sh/api/analytics/install-on-request/365d.json) covering 2025-12-05 through 2026-12-05. Sorting the unique tap-qualified names, excluding the Homebrew namespace and the 24 installed tap formulae, left 47,591 candidates. Python shuffled the sorted names with seed `6061064243986242611`. Each qualified name had equal weight. The snapshot SHA-256 was `46caa5f67d16c90740ce1280b4ebe514b1fbfb718408057007ee9dc6dc8dfe0c`.

## Reinstalls

The running app showed the receipt homepage for all 23 formulae. The Packages table showed 22 descriptions. The [pinned NotesMD formula](https://github.com/yakitrak/homebrew-yakitrak/blob/9d2ba45929571f10c018030fcfeefd3cd1258f9b/notesmd-cli.rb) declares an empty description. Softnet was installed as a dependency of Tart.

| Formula | Version | Receipt description | Homepage |
|---|---|---|---|
| `antoniorodr/memo/memo` | 0.7.0 | CLI app to manage your Apple Notes and Apple reminders | https://github.com/antoniorodr/memo |
| `ddev/ddev/ddev` | 1.25.6 | DDEV | https://github.com/ddev/ddev |
| `facebook/fb/idb-companion` | 1.7.8 | Companion server for automating iOS Simulators | https://fbidb.io |
| `fluxcd/tap/flux` | 2.10.1 | CLI for GitOps continuous delivery | https://fluxcd.io/ |
| `hashicorp/tap/nomad` | 2.1.1 | Nomad | https://www.nomadproject.io/ |
| `metalbear-co/mirrord/mirrord` | 3.294.0 | Connect your local process and your cloud environment | https://mirrord.dev |
| `norwoodj/tap/helm-docs` | 1.14.2 | Automatically generate markdown documentation for helm charts | https://github.com/norwoodj/helm-docs |
| `openclaw/tap/gogcli` | 0.48.2 | Google CLI for Gmail, Calendar, Drive, Docs, Sheets, and more | https://github.com/openclaw/gogcli |
| `openclaw/tap/goplaces` | 0.5.0 | Go client and CLI for the Google Places API (New) | https://github.com/openclaw/goplaces |
| `openclaw/tap/wacli` | 0.26.1 | WhatsApp CLI built on whatsmeow | https://github.com/openclaw/wacli |
| `steipete/tap/gifgrep` | 0.4.6 | Grep the GIF. Stick the landing | https://github.com/steipete/gifgrep |
| `steipete/tap/imsg` | 0.21.1 | Send and read iMessage / SMS from the terminal | https://github.com/openclaw/imsg |
| `steipete/tap/sag` | 0.4.6 | Command-line ElevenLabs TTS with mac-style flags | https://github.com/steipete/sag |
| `wix/brew/applesimutils` | 0.9.12 | Apple simulator utilities | https://github.com/wix/AppleSimulatorUtils |
| `yakitrak/yakitrak/notesmd-cli` | 0.3.9 | Empty upstream | https://github.com/Yakitrak/notesmd-cli |
| `aws/tap/ec2-instance-selector` | 3.1.3 | EC2 Instance Selector is a tool to filter EC2 instance types based on resource criteria | https://github.com/aws/amazon-ec2-instance-selector/ |
| `hashicorp/tap/packer` | 1.16.3 | Packer | https://www.packer.io/ |
| `hashicorp/tap/terraform` | 1.17.3 | Terraform | https://www.terraform.io/ |
| `hashicorp/tap/terraform-ls` | 0.39.1 | Terraform Language Server | https://github.com/hashicorp/terraform-ls |
| `openai/tools/orchard` | 0.58.0 | Orchestrator for running Tart Virtual Machines on a cluster of Apple Silicon devices | https://github.com/openai/orchard |
| `openai/tools/softnet` | 0.26.0 | Software networking with isolation for Tart | https://github.com/openai/softnet |
| `openai/tools/tart` | 2.42.0 | Run macOS and Linux VMs on Apple Hardware | https://github.com/openai/tart |
| `openai/tools/tunnel-client` | 0.0.22 | Customer-run agent for Secure MCP Tunnel | https://github.com/openai/tunnel-client |

## First 20 draws

Two of the original 20 installed. Eight were missing from the two discovery paths. Four of those Harmonybrew formulae were present under `Formula/<initial>/`: evernote2md, redocly-cli, tika and dockcheck. Discovery alone does not establish whether their installs would succeed.

| Draw | Formula | Result |
|---:|---|---|
| 1 | `harmonybrew/core/evernote2md` | Formula missing from the two supported paths |
| 2 | `pgomes13/tap/drift-guard` | Installed |
| 3 | `hamzailyas/tap/stillwright` | Requires a different artifact format |
| 4 | `harmonybrew/core/redocly-cli` | Formula missing from the two supported paths |
| 5 | `chrisfu/proxmark3/proxmark3` | Unsupported runtime dependency declaration |
| 6 | `macos-intel/tap/webp` | Formula missing from the two supported paths |
| 7 | `teddyhuang-00/app/gq` | Rejected archive entry |
| 8 | `jeremyorr4/tap/caged` | Unsupported runtime dependency declaration |
| 9 | `nek0pi/celestine/celestine-md` | Homebrew install method failed |
| 10 | `github/gh/gh` | Isotope |
| 11 | `groundsystems/groundhog/groundhog` | Unsupported platform requirement |
| 12 | `netdur/hugind/hugind` | Rejected archive entry |
| 13 | `harmonybrew/core/tika` | Formula missing from the two supported paths |
| 14 | `gin0606/tap/mdopen` | Formula missing from the two supported paths |
| 15 | `nuonco/tap/nuon@0.19.1141` | Unsupported qualified name |
| 16 | `eclipse-cj/tap/paper-distill-mcp` | Rejected archive entry |
| 17 | `harmonybrew/core/libaec` | Formula missing from the two supported paths |
| 18 | `sergi-learns-devops/kumo/kumo-cli` | Installed |
| 19 | `kwabenantim/chaste/scotch-metis` | Formula missing from the two supported paths |
| 20 | `harmonybrew/core/dockcheck` | Formula missing from the two supported paths |

## Replay with sharded formula discovery

The signed worker found six of the eight previously missing formulae. All six stopped during preparation. The original draw stayed at **2/20 installed**. The active receipts and public commands still matched for drift-guard 5.0.1 and kumo-cli 0.5.2. The replay excluded the GitHub CLI Isotope and used the original sample without replacements.

| Newly discovered formula | Directory | First failure on this Apple Silicon Mac |
|---|---|---|
| harmonybrew/core/evernote2md | `Formula/e/` | The dependency check rejects its build-only Go dependency on the selected source path. |
| harmonybrew/core/redocly-cli | `Formula/r/` | Its npm tarball uses the `.tgz` suffix. The download worker accepts ZIP and `.tar.gz`. Its install method also invokes npm. |
| macos-intel/tap/webp | `Formula/w/` | The dependency check rejects its declarations, which include a tap-qualified CMake build dependency and three tap-qualified runtime libraries. |
| harmonybrew/core/tika | `Formula/t/` | The runner rejects the additional Tika server JAR declared as a resource. |
| harmonybrew/core/libaec | `Formula/lib/` | The dependency check rejects CMake tagged for both build and test. |
| harmonybrew/core/dockcheck | `Formula/d/` | The worker stages regclient, then rejects GitHub’s tag-archive redirect to `codeload.github.com`. |

The five Harmonybrew files were present at [5c46c30](https://github.com/harmonybrew/homebrew-core/tree/5c46c3006a06a3632d6e8c21466ac5f8fa51a397/Formula). WebP was present at [5c27145](https://github.com/macos-intel/homebrew-tap/blob/5c271456e5251d7aede92ab53f06885c1c557549/Formula/w/webp.rb). The worker exhausted the supported paths for mdopen and scotch-metis. The other failures reproduced the categories in the original draw, including the missing `bin/celestine` during the celestine-md install. Each lookup used one immutable revision across all candidate directories.

## 20 installations from the shuffled list

The twentieth install was draw 116. Each installation had an active receipt and a public command resolving to its package directory under `/opt/bru`. Outcomes include discovery failures, unsupported formula names or behavior, and local exclusions. Draw 100 (bb-run) was canceled after preparation stalled, and draw 102 (a third-party hping3 build) was skipped at approval. Neither was counted as an incompatibility.

| Draw | Formula | Version | Published command |
|---:|---|---|---|
| 2 | `pgomes13/tap/drift-guard` | 5.0.1 | `drift-guard` |
| 18 | `sergi-learns-devops/kumo/kumo-cli` | 0.5.2 | `kumo` |
| 25 | `kyoshidajp/tosa/tosa` | v1.0.0 | `tosa` |
| 41 | `mni-cloud/tap/mni` | 1.0.3 | `mni` |
| 47 | `lounge/tap/tuify` | 0.7.0 | `tuify` |
| 48 | `ruphy/sshdb/sshdb` | 0.18.0 | `sshdb` |
| 52 | `morphet81/tools/figma-cli` | 0.2.0 | `fcli` |
| 54 | `yetidevworks/yscan/yscan` | 0.1.1 | `yscan` |
| 57 | `dpc-sdp/bay-cli/bay-cli` | 1.4.14 | `bay` |
| 59 | `imthaghost/goclone/goclone` | 1.2.0 | `goclone` |
| 61 | `stepandel/tap/cantelop` | 0.17.2 | `cantelop` |
| 65 | `ruedigerp/dns-manager/dns-manager` | 1.0.31 | `dns-manager` |
| 68 | `mneves75/tap/healthsync` | 1.0.0 | `healthsync` |
| 70 | `roboalchemist/tap/opsgenie-cli` | 0.2.3 | `opsgenie-cli` |
| 75 | `clouddrove/tap/smurf` | 1.2.1 | `smurf` |
| 80 | `mdomke/git-semver/git-semver` | 6.10.0 | `git-semver` |
| 85 | `slavkluev/tap/ytr` | 0.3.0 | `ytr` |
| 101 | `sntns/tap/nemo` | 0.18.2 | `nemo` |
| 107 | `dwango/yashiro/ysr` | 0.5.0 | `ysr` |
| 116 | `fleralex/tap/certradar-cli` | 0.1.2 | `certradar-cli` |
