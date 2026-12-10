# Binary cask smoke test, December 10, 2026

Tested a locally Developer ID-signed IrnBru 1.0.0 release build from
`Scripts/build-app.sh --stage --release` in a fresh `golden-gate-base` clone
started with `tart run`. The Apple Silicon guest ran macOS 27.2 (26B123) and
started without IrnBru or `/opt/bru`. The signed app CDHash was
`419cd0edcc9b323b84b1876983ae8e2b7964ce68`.

- **Discovery.** After enabling the privileged installer in onboarding, the
  Install Package search showed `codex` with the Homebrew cask label.
- **Ineligible install.** `bru install firefox` exited 1 with `unsupported cask
  requirements`. The inventory stayed empty. [Firefox cask](https://formulae.brew.sh/cask/firefox)
- **Install.** After approval, `bru install codex` downloaded the official
  0.174.0 archive from GitHub. `codex --version` reported `codex-cli 0.174.0`.
  `/opt/bru/bin/codex` resolved to the root-owned executable in the 0.174.0 keg.
  [Homebrew’s 0.174.0 recipe](https://github.com/Homebrew/homebrew-cask/blob/f8c9a87b11b0fa8b66dc76212732eb888faf4e14/Casks/c/codex.rb)
- **Rejected upgrade.** A 0.175.0 metadata fixture added an `app` artifact.
  `bru upgrade codex` exited 1 with `unsupported cask artifact app`. The public
  link, installed version and inventory stayed on 0.174.0.
- **Live upgrade.** With the fixture removed, `bru upgrade codex` used the live
  Homebrew catalog and switched the public link to the 0.175.0 keg after
  approval. `codex --version` and `bru list` both reported 0.175.0.
  [Homebrew’s 0.175.0 recipe](https://github.com/Homebrew/homebrew-cask/blob/ef4c7c9d5c66da0ecd75f3865baa7ef9d6eecc7c/Casks/c/codex.rb)
- **Uninstall.** `bru uninstall codex` removed both versioned kegs and their
  public links. `bru list` returned an empty inventory and the test file under
  `~/.codex` survived.

A loopback HTTPS server inside the clone supplied only the historical install
and rejected-upgrade metadata. Both archives came directly from GitHub. Before
the live upgrade, the test restored the guest’s hosts file and removed the
fixture’s trust setting. It also removed the fixture certificate from the guest
keychain.

The CLI install review opened behind the main IrnBru window. After minimizing
the main window, the guest Dock still overlapped most of the install and upgrade
buttons. Their top edges remained clickable. This belongs to the
[1.x approval window checks](../Planning/irnbru-integration-plan.md#version-1x-approval-window-polish).
