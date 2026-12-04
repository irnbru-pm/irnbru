# Unsupported core formulae on Apple Silicon

The signed Ruby 4.0.10 baseline compared 8,757 core formulae at `7e25ba55f330` with Homebrew `b8443ca5951c`. The 814 formulae below are grouped by the first error that stopped metadata evaluation. Each formula appears once. Fixing one error can expose another in the same recipe.

| First missing feature | Formulae | Examples |
| --- | ---: | --- |
| OS and CPU platform blocks | 203 | `aarch64-elf-binutils`, `adplug`, `ansible@10` |
| Installation paths and path interpolation | 192 | `antidote`, `antigen`, `aravis` |
| Downloads, resources and patches | 75 | `acronym`, `agda`, `ansible@13` |
| Python shebang mixin | 75 | `bpytop`, `bracken`, `cassandra` |
| Compiler and development tool queries | 64 | `ada-url`, `adios2`, `bender` |
| Declarative post-install steps | 51 | `arcadedb`, `boring`, `cfengine` |
| Keg cleaning and bottle eligibility | 51 | `apptainer`, `binutils`, `clamav` |
| Multi-package conflicts | 46 | `atlas`, `bittensor`, `block-goose-cli` |
| Dependency and OS requirement forms | 20 | `cline`, `fdclone`, `fmdiff` |
| Homepage browsed date | 12 | `aptos`, `dcmtk`, `ephemeralpg` |
| External helpers and formula base classes | 11 | `glibc`, `glibc@2.13`, `glibc@2.17` |
| Other formula helpers and constants | 8 | `chocolate-doom`, `crystal`, `nest` |
| Formula and dependency lookups | 6 | `fastlane`, `guile-gnutls`, `haskell-language-server` |

## Platform block results

The December 4 rerun used the baseline’s 25 repository revisions and the same signed Ruby 4.0.10 on Apple Silicon with macOS 27.2.1. The DSL selected the active OS, architecture and named macOS release blocks inside the formula sandbox. Of the 203 formulae in this group, 162 matched Homebrew and 41 reached another missing feature. Twenty-two of those now stop at path helpers, bringing that group to 214.

| Core metadata result | Before | After |
| --- | ---: | ---: |
| Match | 7,917 | 8,079 |
| Unsupported | 814 | 652 |
| Field differences | 26 | 26 |

All 8,813 core and tap comparisons completed. Every previous match still matched. Run `Scripts/check-tap-dsl --compare-to 41405c5f230a280579a2 --jobs 8` to evaluate these pinned inputs again, or `Scripts/check-tap-dsl --replay 51a376d98d117ffc01cf` to read the completed result.

## Formulae by first error

<details>
<summary>OS and CPU platform blocks (203)</summary>

`aarch64-elf-binutils`, `adplug`, `ansible@10`, `ansible@12`, `apcupsd`, `arm-linux-gnueabihf-binutils`,
`arm-none-eabi-binutils`, `asar`, `auditwheel`, `bash-completion@2`, `bc`, `bic`, `buildkit`, `bun`,
`ca-certificates`, `cabal-install`, `cgdb`, `ckan`, `clozure-cl`, `comby`, `conan@1`, `containerd`,
`coreutils`, `cppman`, `cpprestsdk`, `creduce`, `crosstool-ng`, `csound`, `ctags`, `curl`, `curlcpp`,
`curlpp`, `cvs`, `dbus`, `docker`, `dotnet`, `dvd+rw-tools`, `dwm`, `dynomite`, `ed`, `ejabberd`,
`enchant`, `exiftool`, `fastbuild`, `fdroidserver`, `findutils`, `flexiblas`, `fnt`, `fontforge`, `fpc`,
`freedink`, `freeimage`, `freeradius-server`, `freerdp`, `ftnchek`, `fwknop`, `gammaray`, `gawk`, `gcc`,
`gdb`, `gengetopt`, `get_iplayer`, `ghc`, `ghc@9.10`, `ghc@9.12`, `gnu-apl`, `gnu-indent`, `gnu-sed`,
`gnu-tar`, `gnu-time`, `gnu-units`, `gnu-which`, `gnustep-base`, `go`, `gpatch`, `grep`, `groff`,
`guile-fibers`, `hashlink`, `haste-client`, `heimdal`, `hsd`, `hspell`, `ht`, `hub`, `i686-elf-binutils`,
`iconsur`, `icoutils`, `idutils`, `inetutils`, `innotop`, `jove`, `katago`, `kdoctools`, `kpcli`,
`latexindent`, `latexml`, `ldc`, `leapp-cli`, `libconfig`, `libeatmydata`, `libgccjit`, `libnids`,
`libpsl`, `libtool`, `libxaw`, `libxaw3d`, `libxmi`, `liquidctl`, `llvm`, `lsyncd`, `lua@5.4`,
`m68k-elf-binutils`, `make`, `makepkg`, `mas`, `md5sha1sum`, `mips-linux-gnu-binutils`,
`mipsel-linux-gnu-binutils`, `mist-cli`, `mit-scheme`, `mitie`, `mlkit`, `mlton`, `monkeysphere`,
`moreutils`, `mpd`, `mpfr`, `mysql`, `mysql-client`, `mysql-client@9.7`, `mysql@9.7`, `net-snmp`,
`netatalk`, `netcat`, `netmask`, `newsboat`, `nift`, `nu`, `ocl-icd`, `octave`, `ola`,
`opencl-icd-loader`, `openmotif`, `openmsx`, `opensc`, `openvino`, `otf2bdf`, `pacvim`,
`percona-toolkit`, `perl-dbd-mysql`, `pinfo`, `pioneer`, `plog`, `plzip`, `podman`, `podofo`, `ponysay`,
`povray`, `prodigal`, `pyenv-virtualenv`, `pypy`, `pypy3.11`, `pypy3.12`, `pyqt`, `pyside`, `qt`,
`qtmultimedia`, `quilt`, `rawtoaces`, `retdec`, `riscv64-elf-binutils`, `root`, `rrdtool`, `rust`,
`samba`, `sdcc`, `smlnj`, `solid`, `srecord`, `stellar-core`, `strip-nondeterminism`, `swiftly`,
`tailscale`, `tinyframe`, `traildb`, `udunits`, `unrtf`, `unxip`, `util-linux`, `vapoursynth`,
`vineyard`, `vis`, `vlang`, `vorbis-tools`, `wdiff`, `x86_64-elf-binutils`, `x86_64-linux-gnu-binutils`,
`xboard`, `xcbeautify`, `xsd`, `z3`, `zsh`

</details>

<details>
<summary>Installation paths and path interpolation (192)</summary>

`antidote`, `antigen`, `aravis`, `atuin-server`, `augeas`, `autoenv`, `autojump`, `awscli@1`,
`babelfish`, `bash`, `bash-git-prompt`, `burp`, `caddy`, `cc65`, `chisel`, `chruby`, `code-server`,
`csmith`, `cwb3`, `czkawka`, `ddclient`, `docker-buildx`, `docker-compose`, `dsda-doom`, `dsvpn`,
`durdraw`, `dvm`, `easy-rsa`, `epics-base`, `erlang`, `erlang@26`, `erlang@27`, `erlang@28`, `fail2ban`,
`fheroes2`, `firefoxpwa`, `forgejo-runner`, `forgit`, `fourstore`, `freediameter`, `fzf`, `fzf-tab`,
`geometry`, `git-extras`, `gitea-runner`, `glassfish`, `gnu-chess`, `gnupg@1.4`,
`google-authenticator-libpam`, `gpsd`, `grafana-alloy`, `grails`, `graphqlite`, `gromacs`, `gtk+`,
`guile`, `h2o`, `haxe`, `hive`, `homeshick`, `honker`, `httpd`, `icecream`, `jabba`, `kics`, `kube-ps1`,
`lesspipe`, `lgeneral`, `libgxps`, `libxslt`, `lighttpd`, `liquibase`, `liquidprompt`, `lla`, `llnode`,
`llvm@19`, `llvm@20`, `llvm@21`, `llvm@22`, `lmod`, `logstash`, `logtalk`, `man-db`, `mcabber`,
`mecab-ipadic`, `mecab-jumandic`, `mecab-ko-dic`, `mecab-unidic`, `mecab-unidic-extended`, `modules`,
`monitoring-plugins`, `mpv`, `nagios-plugins`, `nano`, `neko`, `nodebrew`, `nuvie`, `nvm`, `opencolorio`,
`openjazz`, `openliberty-jakartaee8`, `openliberty-jakartaee9`, `openliberty-microprofile4`,
`openliberty-webprofile8`, `openliberty-webprofile9`, `opensearch`, `opensearch-dashboards`,
`openssh-sk-provider`, `pam-u2f`, `passenger`, `payara`, `pgbadger`, `php`, `php@8.1`, `php@8.2`,
`php@8.3`, `php@8.4`, `php@8.5`, `phpmyadmin`, `pinentry-mac`, `pipewire-gstreamer`, `podiff`,
`powerlevel10k`, `proof-general`, `proper`, `qtbase`, `redshift`, `rizin`, `rocq-elpi`, `rtf2latex2e`,
`ruby@3.1`, `ruby@3.2`, `ruby@3.3`, `ruby@3.4`, `runit`, `rust-wasm`, `rustypaste`, `rustypaste-cli`,
`ry`, `sac`, `scala`, `scala@2.12`, `scala@2.13`, `scala@3.3`, `sdlpop`, `sftpgo`, `socket_vmnet`,
`socktainer`, `spaceship`, `stk`, `subversion`, `tig`, `tkey-ssh-agent`, `tmux`, `todo-txt`, `tomcat`,
`tomcat-native`, `tomcat@10`, `tomcat@9`, `tomee-plume`, `tomee-plus`, `tomee-webprofile`, `tpm`,
`uutils-coreutils`, `uutils-diffutils`, `uutils-findutils`, `uutils-grep`, `uutils-sed`, `vlmcsd`,
`vsftpd`, `vulkan-extensionlayer`, `vulkan-profiles`, `vulkan-tools`, `vulkan-validationlayers`, `xinit`,
`yubikey-agent`, `zimfw`, `zinit`, `zplug`, `zsh-autocomplete`, `zsh-autopair`, `zsh-autosuggestions`,
`zsh-completions`, `zsh-f-sy-h`, `zsh-fast-syntax-highlighting`, `zsh-git-prompt`,
`zsh-history-substring-search`, `zsh-navigation-tools`, `zsh-syntax-highlighting`,
`zsh-system-clipboard`, `zsh-vi-mode`, `zsh-you-should-use`

</details>

<details>
<summary>Downloads, resources and patches (75)</summary>

`acronym`, `agda`, `ansible@13`, `argyll-cms`, `astroterm`, `awscli`, `berkeley-db`, `berkeley-db@5`,
`bsc`, `btllib`, `buku`, `cobo-cli`, `coccinelle`, `container-structure-test`, `crytic-compile`,
`cubelib`, `curl-impersonate`, `darkice`, `dotnet@10`, `dxpy`, `fanficfare`, `fava`, `flexget`,
`freebayes`, `fusesoc`, `gucharmap`, `hercules`, `hermes-agent`, `hopenpgp-tools`, `httptap`, `iblinter`,
`ipopt`, `jiratui`, `keepkey-agent`, `lanraragi`, `lc0`, `leela-zero`, `libkrunfw`, `libsigrok`, `luvit`,
`maigret`, `megatools`, `memtester`, `mistral-vibe`, `moon`, `mupen64plus`, `mysql-to-sqlite3`, `nessie`,
`offlineimap`, `ollama`, `opencv@4`, `oterm`, `otf2`, `pachi`, `pdm`, `percona-xtrabackup@8.0`,
`pyspelling`, `qtwebengine`, `raven`, `rbtools`, `safety`, `scoutsuite`, `scrcpy`, `semgrep`,
`shallow-backup`, `sherlock`, `sigstore`, `sing-box`, `slither-analyzer`, `snowflake-cli`,
`sqlite3-to-mysql`, `standardese`, `vtk`, `x86_64-elf-grub`, `zabbix-cli`

</details>

<details>
<summary>Python shebang mixin (75)</summary>

`bpytop`, `bracken`, `cassandra`, `chapel`, `chrome-export`, `cppcms`, `cvs-fast-export`, `ddgr`,
`deheader`, `distribution`, `dovi_convert`, `fb-client`, `ffind`, `getmail6`, `git-archive-all`,
`git-filter-repo`, `git-format-staged`, `git-remote-hg`, `git-tools`, `git-when-merged`, `glib`,
`global`, `gobject-introspection`, `google-java-format`, `grc`, `gupnp`, `gyb`, `hg-fast-export`,
`httpstat`, `icdiff`, `imgp`, `iproute2mac`, `jdtls`, `klee`, `lensfun`, `libbtbb`, `libgusb`, `libjcat`,
`libxmlb`, `lorem`, `meta-package-manager`, `nanopb`, `nicovideo-dl`, `nodeenv`, `notmuch`, `pastebinit`,
`pawk`, `peru`, `pidcat`, `polynote`, `prestodb`, `quex`, `recon-ng`, `redex`, `repo`, `resty`, `sby`,
`setconf`, `simgrid`, `ski`, `speedtest-cli`, `sqlmap`, `storm`, `swift`, `tccutil`, `texlive`, `thrax`,
`trinity`, `trino`, `virt-manager`, `watchman`, `whatmp3`, `woof`, `xcode-build-server`, `yelp-tools`

</details>

<details>
<summary>Compiler and development tool queries (64)</summary>

`ada-url`, `adios2`, `bender`, `bfs`, `bibtexconv`, `botan`, `btop`, `c-blosc2`, `ccache`, `cdktf`,
`cdo`, `clipboard`, `clisp`, `dnstracer`, `dotnet@8`, `dotnet@9`, `dvr-scan`, `dwarfs`, `dynare`,
`esbmc`, `esphome`, `fastfetch`, `gimme-aws-creds`, `graph-tool`, `grokj2k`, `gsmartcontrol`,
`keeper-commander`, `kimi-cli`, `kuzu`, `ladybug`, `libsbol`, `libunicode`, `manim`, `mdk`, `micromamba`,
`mlx-c`, `mono`, `mu`, `mysql@8.4`, `ncmpc`, `neovide`, `nghttp2`, `node`, `node@24`, `openal-soft`,
`openldap`, `organize-tool`, `osrm-backend`, `plutobook`, `plutoprint`, `qca`, `qemu`, `qxmpp`, `seqan3`,
`spidermonkey`, `spidermonkey@140`, `svlang`, `swiftplantuml`, `synergy-core`, `tsduck`, `vampire`,
`vroom`, `vte3`, `wxmaxima`

</details>

<details>
<summary>Declarative post-install steps (51)</summary>

`arcadedb`, `boring`, `cfengine`, `container`, `cracklib`, `gdk-pixbuf`, `gnupg`, `gnutls`, `gtk+3`,
`i2pd`, `janet`, `libressl`, `librsvg`, `mariadb@10.11`, `mariadb@10.5`, `mariadb@10.6`, `mariadb@11.4`,
`mariadb@11.8`, `mariadb@12.3`, `mysql@8.0`, `nagios`, `nethack`, `openssh`, `openssl@3`, `openssl@3.0`,
`openssl@3.6`, `openssl@4`, `percona-server@8.0`, `percona-server@8.4`, `postgresql@13`, `postgresql@14`,
`postgresql@15`, `postgresql@16`, `postgresql@17`, `postgresql@18`, `postgresql@19`, `pypy3.10`,
`python-freethreading`, `python@3.12`, `python@3.13`, `python@3.14`, `python@3.15`, `quictls`, `redis`,
`rustup`, `sbtenv`, `scalaenv`, `tronbyt-server`, `unbound`, `webp-pixbuf-loader`, `wemux`

</details>

<details>
<summary>Keg cleaning and bottle eligibility (51)</summary>

`apptainer`, `binutils`, `clamav`, `composer`, `gcc@10`, `gcc@11`, `gcc@12`, `gcc@13`, `gcc@14`,
`gcc@15`, `gcc@9`, `gosu`, `graphicsmagick`, `gstreamer`, `hunspell`, `imagemagick`, `imagemagick-full`,
`imagemagick@6`, `inspircd`, `ircd-hybrid`, `jnethack`, `llvm@14`, `llvm@15`, `llvm@16`, `llvm@17`,
`llvm@18`, `minimal-racket`, `mintoolkit`, `nginx`, `ocaml`, `ocaml@4`, `osinfo-db-tools`, `periphery`,
`perl`, `proj`, `python@3.10`, `python@3.11`, `python@3.9`, `r`, `screenfetch`, `slashem`, `spack`,
`swift-format`, `unnethack`, `verilator`, `virtuoso`, `xapian`, `yaws`, `zig`, `zig@0.15`, `zig@0.16`

</details>

<details>
<summary>Multi-package conflicts (46)</summary>

`atlas`, `bittensor`, `block-goose-cli`, `btcli`, `btpd`, `cern-ndiff`, `cocogitto`, `cog`, `cogapp`,
`etsh`, `ex-vi`, `flow`, `flow-cli`, `flow-control`, `gastown`, `genometools`, `goose`, `goose-lang`,
`libslax`, `lsusb`, `lsusb-laniksj`, `macvim`, `mariadb`, `mongodb-atlas-cli`, `moor`, `ndiff`, `nim`,
`nmap`, `oils-for-unix`, `opentofu`, `pdf2image`, `pdftohtml`, `percona-server`, `poppler`, `qt-mariadb`,
`qt-mysql`, `qt-percona-server`, `qt@5`, `rakudo-star`, `sequoia-sq`, `sq`, `squirrel-lang`, `tenv`,
`tofuenv`, `usbutils`, `xpdf`

</details>

<details>
<summary>Dependency and OS requirement forms (20)</summary>

`cline`, `fdclone`, `fmdiff`, `ghc@9.4`, `ghc@9.6`, `ghc@9.8`, `glyph`, `graalvm`, `manticoresearch`,
`objfw`, `openj9`, `openjdk`, `openjdk@11`, `openjdk@17`, `openjdk@21`, `openjdk@25`, `openjdk@8`,
`sourcedocs`, `zig@0.14`, `zigup`

</details>

<details>
<summary>Homepage browsed date (12)</summary>

`aptos`, `dcmtk`, `ephemeralpg`, `got`, `harlequin`, `kcgi`, `linux-headers@4.4`, `oxen`, `papilo`,
`scip`, `sf`, `soplex`

</details>

<details>
<summary>External helpers and formula base classes (11)</summary>

`glibc`, `glibc@2.13`, `glibc@2.17`, `po4a`, `portable-libffi`, `portable-libxcrypt`, `portable-libyaml`,
`portable-openssl`, `portable-ruby`, `portable-zlib`, `xmltoman`

</details>

<details>
<summary>Other formula helpers and constants (8)</summary>

`chocolate-doom`, `crystal`, `nest`, `rdkit`, `ruby`, `whisper.cpp`, `wildfly-as`, `wxwidgets@3.2`

</details>

<details>
<summary>Formula and dependency lookups (6)</summary>

`fastlane`, `guile-gnutls`, `haskell-language-server`, `numpy`, `vim`, `vim-classic`

</details>
