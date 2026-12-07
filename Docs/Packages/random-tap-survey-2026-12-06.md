# Third-party tap launch sample, December 6, 2026

## Findings

Ten of 25 popular formulae and four of 25 long-tail formulae published. The popular cohort included six archive rejections. Daytona and Lightpanda ship standalone executables, Linear ships an xz-compressed tarball, and three other downloads failed archive member checks. They need different handling.

The smallest publication gap with a concrete payoff is inert documentation. Speedtest, Hi and Verdictan all produced staged executables. Their manifests also included a man page or files under `share/doc/<formula>/`, paths the helper rejects. Start with bounded, non-executable regular files in those locations, retain path and collision checks, and replay all three through publication. The next independent sample should use install-request weighting if the release question is how often a user's requested install succeeds.

## Method

The annual Homebrew install-on-request snapshot covered December 6, 2025 through December 6, 2026. It contained 47,721 distinct non-Homebrew tap-qualified names with 8,082,533 requests. The top 200 accounted for 6,588,134 requests (81.5%). We drew 25 names uniformly without replacement from those 200 and another 25 from the remaining 47,521. Previously tested names remained eligible. The two samples measure coverage by formula within each group. Neither the pooled pass rate nor the popular sample's pass rate estimates the share of install requests served. [Homebrew analytics](https://formulae.brew.sh/api/analytics/install-on-request/365d.json)

On Apple Silicon running macOS 27.2.1, the installed signed worker evaluated each resolvable formula at a pinned tap revision. A pass required a matching staged identity and successful review, sealing and publication by the Swift installation fixture in a disposable prefix. This exercise did not use the live approval UI, modify the live prefix, run each installed command, or compare its behavior against Homebrew. The table records the first failure observed. A formula can encounter additional failures after that one is fixed.

Seed `2026120601` · snapshot SHA-256 `6b299b930b437531f8e9eb7cb74e0b6b725d50dd90cb5a16b85bdacaf30bb6e3` · worker SHA-256 `98a6fda75f5eb393b6cb88af00d6338f45e8cb7cca5d429ac1f99f455468d72a` · FormulaRuby CDHash `a69a935b8ff9bb226c64dcbd135e2c04c17f56b5`.

To run another sample, save an analytics snapshot, build the Swift tests in the matching checkout, and run the sampler with a fresh seed and state directory. Reusing the snapshot, seed and state resumes the same sample with its recorded pins and completed checks.

```sh
swift build --build-tests
Scripts/sample-tap-installs snapshot.json --seed 2026120601 --state Build/tap-launch-sample/run
```

## Top 200

10 of 25 published.

| Formula | Tap revision | Outcome | Version or first blocker |
|---|---|---|---|
| `daytonaio/cli/daytona` | [3a4526b3edc5](https://github.com/daytonaio/homebrew-cli/tree/3a4526b3edc5a5ab2a92afab5e6e782a4dae4065) | Archive format | expected a ZIP or gzip-compressed tar archive |
| `twittemb/formulae/xcodecoverageconverter` | [cf8a7b7eabf2](https://github.com/twittemb/homebrew-formulae/tree/cf8a7b7eabf24a5a043753102f2c6746d9d3f138) | Platform requirement | formula platform requirements require review |
| `temporalio/brew/tcld` | [6a00126ddd31](https://github.com/temporalio/homebrew-brew/tree/6a00126ddd31e102dd5d9ee6016c97e39ab1d7d3) | Archive member | unsafe package path component: ".brew" |
| `derailed/k9s/k9s` | [3a86d7f85da9](https://github.com/derailed/homebrew-k9s/tree/3a86d7f85da9b04cbdf0ac26bb04446bfc8d4051) | Published | 0.51.0 |
| `steipete/tap/gifgrep` | [fae329075442](https://github.com/steipete/homebrew-tap/tree/fae32907544210005f41fca2d2c468b96ddb5b7c) | Published | 0.4.6 |
| `arthur-ficial/tap/apfel` | [0ec017d9343a](https://github.com/arthur-ficial/homebrew-tap/tree/0ec017d9343ac8602261914bc6dcb0882b1dd72b) | Platform requirement | formula platform requirements require review |
| `multica-ai/tap/multica` | [0f28e17afd2f](https://github.com/multica-ai/homebrew-tap/tree/0f28e17afd2fb8f7b334024ca1c8330d31d9f5a0) | Published | 0.14.1 |
| `bufbuild/buf/buf` | [644a3848ef9b](https://github.com/bufbuild/homebrew-buf/tree/644a3848ef9bc652eea49a4a6cd264dd2b78d2f7) | Dependency tags | only plain runtime dependencies are supported |
| `schpet/tap/linear` | [7d4dfe16216a](https://github.com/schpet/homebrew-tap/tree/7d4dfe16216a123359ec468ccea9986dc5457d7b) | Archive format | expected a ZIP or gzip-compressed tar archive |
| `lightpanda-io/browser/lightpanda` | [5eb091de3034](https://github.com/lightpanda-io/homebrew-browser/tree/5eb091de3034f3649709581da171a62f678fae3e) | Archive format | expected a ZIP or gzip-compressed tar archive |
| `terraform-docs/tap/terraform-docs` | [0e7937f3b66c](https://github.com/terraform-docs/homebrew-tap/tree/0e7937f3b66c6a9903831cdbe1da87c45369a555) | Published | 0.25.1 |
| `postmanlabs/postman-insights-agent/postman-insights-agent` | [0401d52617a6](https://github.com/postmanlabs/homebrew-postman-insights-agent/tree/0401d52617a6723a17e2b226f23bd9b1e51cf028) | Published | 0.41.2 |
| `jakewharton/repo/diffuse` | [4cd4e4c7999a](https://github.com/jakewharton/homebrew-repo/tree/4cd4e4c7999a5ee2bb3b9b73b5d6f628eca18103) | Homebrew metadata lookup | Homebrew API lookup requested inside sandbox |
| `puma/puma/puma-dev` | [5960519de5e5](https://github.com/puma/homebrew-puma/tree/5960519de5e559a6326626643c0a7e4b2fd9832d) | Published | 0.18.3 |
| `norwoodj/tap/helm-docs` | [7acbc60c7124](https://github.com/norwoodj/homebrew-tap/tree/7acbc60c7124d52ac872c8e0bfb10e2cd9737dc9) | Published | 1.14.2 |
| `gentleman-programming/tap/gga` | [ce4e2970a516](https://github.com/gentleman-programming/homebrew-tap/tree/ce4e2970a516c84ebd1cf4e22b8bf518d5a08160) | Archive member | expected a bounded regular tar member |
| `tursodatabase/tap/turso` | [5581b66f0c35](https://github.com/tursodatabase/homebrew-tap/tree/5581b66f0c35cb53dcd347252f8b9dfce818ee9d) | Formula hook | formula hooks require review |
| `openclaw/tap/wacli` | [cd72c660226e](https://github.com/openclaw/homebrew-tap/tree/cd72c660226e5059c0fd1423262c348521e77a4a) | Published | 0.27.0 |
| `teamookla/speedtest/speedtest` | [1ff487f465bb](https://github.com/teamookla/homebrew-speedtest/tree/1ff487f465bb01c3007c0bc17f1f793244ee2eaa) | Publication | Receipt rejected (share/man/man5/speedtest.5) |
| `mostlygeek/llama-swap/llama-swap` | [e556c3d3df66](https://github.com/mostlygeek/homebrew-llama-swap/tree/e556c3d3df660fa0c01f8733911697447bd2f363) | Published | 279 |
| `buildpacks/tap/pack` | [058439cca5a4](https://github.com/buildpacks/homebrew-tap/tree/058439cca5a45e7cf21c5c1471382739cdaf4422) | Published | 0.40.11 |
| `symfony-cli/tap/symfony-cli` | [cfee3f3d3b55](https://github.com/symfony-cli/homebrew-tap/tree/cfee3f3d3b556ca07939c7ee861ab7a1636df1a2) | Dependency tags | only plain runtime dependencies are supported |
| `steipete/tap/bird` | [fae329075442](https://github.com/steipete/homebrew-tap/tree/fae32907544210005f41fca2d2c468b96ddb5b7c) | Formula undiscovered | formula not found at pinned tap revision |
| `gromgit/fuse/ntfs-3g-mac` | [58a2bef7d0a9](https://github.com/gromgit/homebrew-fuse/tree/58a2bef7d0a9064caa0fac01b871eb5e3fecc00d) | Platform requirement | formula platform requirements require review |
| `shopify/shopify/shopify-cli` | [f9e9657be704](https://github.com/shopify/homebrew-shopify/tree/f9e9657be70436cf945e924d107576c59df0905f) | Archive member | unsafe package path component: ".gitkeep" |

## Remaining ranks

4 of 25 published.

| Formula | Tap revision | Outcome | Version or first blocker |
|---|---|---|---|
| `takesako/nfcidm/nfcidm` | [ae37cc9e103c](https://github.com/takesako/homebrew-nfcidm/tree/ae37cc9e103cccd589d4d5ed1da691be09c8062a) | Platform requirement | formula platform requirements require review |
| `jvm/tap/raindrop-cli` | [d61fac843313](https://github.com/jvm/homebrew-tap/tree/d61fac843313e675a6bfefbd0c2d6fbbe7f1eacf) | Homebrew metadata lookup | Homebrew API lookup requested inside sandbox |
| `0xlxx/tap/bitwarden-backup` | [e90c2b588129](https://github.com/0xlxx/homebrew-tap/tree/e90c2b588129d5e0e8b3997c3908b612fdfc422e) | Python version | Python virtualenv requires a declared python@3.13 dependency |
| `antflydb/taps/antfly` | [659ab5dd9035](https://github.com/antflydb/homebrew-taps/tree/659ab5dd9035fb3ebc540d47ca0ddc6d5d25abf7) | Formula hook | formula hooks require review |
| `umars28/tap/sshm` | [0dac4b603bc2](https://github.com/umars28/homebrew-tap/tree/0dac4b603bc2d0daf520c00c3077d549a4784d21) | Dependency tags | only plain runtime dependencies are supported |
| `corvidlabs/tap/hi` | [d0045f542e4f](https://github.com/corvidlabs/homebrew-tap/tree/d0045f542e4f7c1219cc75f5949a8e3a552ad4c8) | Publication | Receipt rejected (share/doc/hi/README.md, share/doc/hi/THIRD-PARTY-LICENSES.md) |
| `wiebe-xyz/buddy-tools/jirabuddy` | [7df89d77b0d7](https://github.com/wiebe-xyz/homebrew-buddy-tools/tree/7df89d77b0d702fecd935be81c1828631b5dd4df) | Published | 0.0.226 |
| `omardin14/tap/scrum-agent` | [52756f75d259](https://github.com/omardin14/homebrew-tap/tree/52756f75d25916d15a4669c4c814c6d574fbd5e3) | Python version | Python virtualenv requires a declared python@3.13 dependency |
| `wikilayer/tap/wikilayer` | [756ca8790b88](https://github.com/wikilayer/homebrew-tap/tree/756ca8790b88a50b92b294995257195c8c6804b9) | Dependency setup | postgresql@16: step 2 (init_data_dir): requires execution or paths outside the unpublished keg |
| `cleberalves40/tap/octobrew-tui` | [82a9b2df4d40](https://github.com/cleberalves40/homebrew-tap/tree/82a9b2df4d408c2b33fa4801c98834c165b944eb) | Dependency tags | only plain runtime dependencies are supported |
| `wignerstan/tap/sing-box-wigner` | — | Tap unresolved | Could not pin public GitHub HEAD |
| `saberapp/tap/saber` | [5d2a4f8faeb4](https://github.com/saberapp/homebrew-tap/tree/5d2a4f8faeb449d5e6408d2202a79c91fcb766f8) | Published | 0.1.14 |
| `moonfruit/tap/libbox` | [ef3e7ca810f3](https://github.com/moonfruit/homebrew-tap/tree/ef3e7ca810f37ac141b2dd39ad60a45545467477) | Formula undiscovered | formula not found at pinned tap revision |
| `orgmentem/tap/zotio` | [a2c3b4b534d7](https://github.com/orgmentem/homebrew-tap/tree/a2c3b4b534d72b1f4bb368fcddcd52015eecf7c0) | Formula undiscovered | formula not found at pinned tap revision |
| `moonfruit/tap/geo` | [ef3e7ca810f3](https://github.com/moonfruit/homebrew-tap/tree/ef3e7ca810f37ac141b2dd39ad60a45545467477) | Artifact download | artifact download returned 401 Unauthorized |
| `burnt-labs/xion/xiond@12` | — | Name syntax | Versioned name rejected |
| `joshduffy/tap/readback` | — | Tap unresolved | Could not pin public GitHub HEAD |
| `harmonybrew/core/videoalchemy` | [5c46c3006a06](https://github.com/harmonybrew/homebrew-core/tree/5c46c3006a06a3632d6e8c21466ac5f8fa51a397) | Formula undiscovered | formula not found at pinned tap revision |
| `harmonybrew/core/webpod` | [5c46c3006a06](https://github.com/harmonybrew/homebrew-core/tree/5c46c3006a06a3632d6e8c21466ac5f8fa51a397) | Homebrew metadata lookup | Homebrew API lookup requested inside sandbox |
| `brewsci/bio/vcfexpress` | [aaa192db5adc](https://github.com/brewsci/homebrew-bio/tree/aaa192db5adc62c0b933172a3c5d80f8bf82e149) | Artifact download | artifact download returned 401 Unauthorized |
| `szabado/tools/mssh` | [a644c6a98659](https://github.com/szabado/homebrew-tools/tree/a644c6a986594a4c85d475576eadd86d18d61133) | Checksum | vendor archive checksum mismatch |
| `finally-studio/tap/splitpdf` | [d142697bd992](https://github.com/finally-studio/homebrew-tap/tree/d142697bd992d7c1bea9a27b4ffce895f049785f) | Dependency setup | gnupg: step 2 (terminate_process): requires execution or paths outside the unpublished keg |
| `verdictan/tap/verdictan` | [15979fb11f41](https://github.com/verdictan/homebrew-tap/tree/15979fb11f4153a70f0acbeca488162de9e8bff3) | Publication | Receipt rejected (share/doc/verdictan/THIRD_PARTY_NOTICES.md) |
| `circlesac/tap/oneup` | [9ffa8acc090f](https://github.com/circlesac/homebrew-tap/tree/9ffa8acc090f0f9650591eccace6a56072a5e5e2) | Published | 26.10.0 |
| `hotoo/tap/rm-trash` | [6563983ac5a9](https://github.com/hotoo/homebrew-tap/tree/6563983ac5a9514e6644a5bb14dfc192f47905fa) | Published | 1.2.3 |

## Replay after generalizing receipt validation

With the same signed preparation worker and tap pins, all 17 formulae that staged also published in the disposable prefix. The popular cohort rose from 10 to 11 of 25 and the remaining ranks from 4 to 6 of 25. All 14 earlier successes published again. The other 33 draws stopped before publication.

A separate replay checked the targets of the published symlinks for Speedtest, Hi and Verdictan. It verified Speedtest's section 5 manual and the Markdown files under both packages' documentation directories. No package-specific entries were added.

## Replay after third-party bottle support

The signed worker at commit `2a06c73` replayed the same 50 names and tap pins. Publication rose from 17 to 21, with 12 of 25 popular formulae and 9 of 25 in the remaining ranks. All 17 previous successes published again. The worker SHA-256 was `5372b21d6507af0244d268e1ee6892cb954dd8d84ba11e99dac9229a5593c076`.

| Newly published formula | Bottle version | Verified public command in disposable prefix |
|---|---|---|
| `temporalio/brew/tcld` | 0.55.0 | `bin/tcld` |
| `moonfruit/tap/geo` | 1.1_3 | `bin/geo` |
| `brewsci/bio/vcfexpress` | 0.3.6 | `bin/vcfexpress` |
| `takesako/nfcidm/nfcidm` | 0.5.5 | `bin/nfcidm` |

GHCR served both Geo and Vcfexpress with anonymous pull tokens. The relocated Vcfexpress executable passed strict code-signature verification, and both OpenSSL load commands resolved by name to `/opt/bru/opt/openssl@3/lib/`. An x86_64-only test formula failed the architecture check on this arm64 host. Apfel passed its architecture requirement and reached a later worker rejection for its output file type.

## Replay after standalone Mach-O support

The signed worker built from `7870a07` published Daytona 2.8.0 and Lightpanda 1.0.7 in disposable prefixes using their pinned formulae. Both formulae rename a standalone download in `bin.install` and omit `:nounzip`. The executable at `bin/daytona` matched the formula SHA-256 `be2043a47a7b6dc4c99137b82b18c5d287765efa8dd169a246c1f9eaf3612003`. The executable at `bin/lightpanda` matched `5dd68481f143d373bde21e1d7c567b39e36d962ed8acddf95f6992cfceafbbbc`.

The independent replay of the same 50 names and pins yielded 23 publications, up from 21. The popular cohort rose from 12 to 14 of 25. The remaining ranks yielded 9 of 25. All 21 previous successes published again. Worker SHA-256 `23f64c3ddcf2e9a1265ff3aaeab845d18e11e8781b158626d7c9d089434a24b2`.

## Replay after Git PAX comment support

The signed worker built from `1c0029f` published `gentleman-programming/tap/gga` 2.10.1 at the original pin. The macOS publication fixture produced the command and its library files. With that prefix mounted read-only at `/opt/bru` in an offline Linux container, an unprivileged invocation of `/opt/bru/bin/gga version` from `/tmp` printed `gga v2.10.1`. A Bash trace confirmed that GGA sourced `providers.sh`, `cache.sh`, and `pr_mode.sh` from `/opt/bru/opt/formula.gentleman-programming.tap.gga/libexec/lib`.

The same 50 names and tap pins produced 24 publications, up from 23. The popular cohort reached 15 of 25 and the remaining ranks stayed at 9 of 25. All previous successes published again. Shopify advanced past its dotfile and stopped at the archive member count limit. Worker SHA-256 `d26307f893123f32208bd4eab00f384a6372184f289c69e28be9d5fb7d4a0487`.

## Replay after sandboxed npm support

The same sample and tap pins produced **29 publications out of 50**, up from 24. The top-200 cohort rose from 15 to 18 of 25, and the remaining ranks rose from 9 to 11 of 25. All previous successes published again. The five additions were Shopify CLI, Raindrop CLI and Webpod through npm, Apfel through confined command aliases, and Diffuse through its declared OpenJDK dependency lookup. Of the remaining 21, 18 failed preparation, two tap repositories could not be resolved and one name was unsupported. Worker SHA-256 `558a57b34ba115df74bfba2bb77f179c5323fe9389641f6471b659f36ab23666`.

At tap commit `f9e9657be70436cf945e924d107576c59df0905f`, Shopify CLI 5.2.1 shipped 679 archive members. The signed Node 26.14.0 and npm 11.21.3 build tools packed and installed the formula's buildpath inside Seatbelt. The download worker recorded 131 registry and source downloads, including 49 distinct tarballs. The helper fixture reviewed, sealed and published 1,452 Shopify keg entries. Running that published prefix at `/opt/bru` in a disposable Apple Silicon macOS VM returned `5.2.1` from `shopify version` and displayed the command help. Its bundled esbuild executable reported 0.28.1, and its native ast-grep module parsed JavaScript.

## Replay with temporary source-build dependencies

The same 50 names and tap pins yielded **30 publications**, up from 29. Buf was the addition. All 29 previous successes published again. The top-200 cohort reached 19 of 25 and the remaining ranks stayed at 11 of 25. Seventeen formulae failed preparation, two taps could not be resolved and one name was unsupported. Worker SHA-256 `67a754a587a679c15e248139a0664e321b7da9a59b2bd9699c1fa4746f9e6a69`.

In a clean Apple Silicon macOS VM with no Go or IrnBru packages installed, the signed worker built Buf 1.76.0 at tap commit `644a3848ef9bc652eea49a4a6cd264dd2b78d2f7` using a temporary Go 1.27.4 bottle and an offline module proxy. The helper publication fixture sealed the VM's staged files. With the published prefix copied back to the VM at `/opt/bru`, `buf --version` printed `1.76.0` and `bru list` showed only Buf. Both protoc plugins, all three shell completions and the Buf man page were present. The temporary Go toolchain and module cache were gone.

## Replay with Homebrew’s CMake provider

The same 50 names and tap pins yielded **32 publications**, up from 30. All 30 previous successes published again. Symfony CLI passed after optional dependencies were skipped. Octobrew TUI passed with the pinned Homebrew CMake provider and staged FTXUI dependency. The top-200 cohort reached 20 of 25 and the remaining ranks reached 12 of 25. Worker SHA-256 `eaf1f8db0eae7b645527ff4cf562f0e6254813b52097719848502345681c5f2f`.

The helper publication fixture published Octobrew TUI 1.0.1 and FTXUI 7.0.3. Using that prefix at `/opt/bru` in a clean Apple Silicon macOS VM, the command passed the tap’s version, help and unknown-option tests. All three FTXUI library references resolved under `/opt/bru/opt/ftxui`. CMake and Ninja were build-only dependencies.

## Replay with optional tap post-install hooks and additional archive formats

The signed worker published **35 of 50** packages with the helper publication fixture. All 32 previous successes passed. The top-200 cohort reached 22 of 25 and the remaining ranks reached 13 of 25. Both cohorts and all previously recorded tap revisions matched the preceding replay. The sample also recorded the newly resolved versioned cask’s tap revision and Turso’s dependency tap revision. Worker SHA-256 `d657ce4cc8fc5489745841bd169e8f0e062041055065a6ed2718e0bb03cf0171`.

Linear 4.0.0 installed from its XZ-compressed tar archive. Antfly 0.3.2 and Turso 1.0.34 installed with their optional Ruby post-install hooks unchecked. Turso also published its pinned sqld dependency. All three commands printed their versions from isolated helper-published prefixes. Separate review and sandbox tests exercised a checked hook.

Of the 15 remaining names, two taps could not be resolved. Three names were absent at their tap pins (videoalchemy, libbox and bird), scrum-agent was disabled upstream, and mssh failed its checksum. Versioned-name lookup found xiond@12, a standalone executable cask with a postflight hook. Zotio also declares a postflight action. Both exceed the supported binary-cask rules.

## Replay with Git commit pins and Xcode builds

The signed worker published **37 of 50** at the same tap pins, including all 35 from the preceding full replay. XcodeCoverageConverter and Wikilayer were the additions. Antfly and Diffuse passed on retry after a download error and a checker timeout. Worker SHA-256 `279a79fc830e52eecb74db36634e2f7e8e0dd18bd5304013259df2990bf00f77`.

XcodeCoverageConverter built with the selected Xcode 27.2. The worker verified source commit `c27ddccc0b9e4694b5e42dbc5db81b94ea1d27f2` and swift-argument-parser commit `223d62adc52d51669ae2ee19bdb8b7d9fd6fcd9c` before the offline SwiftPM build. The helper-published `xcc` reported 0.2.2 and converted the upstream test fixture to a Cobertura document with 33 classes. Source and bottle resolution tests cover minimum Xcode versions and the build-only tag.
