# Independent Isotope updates · #68

On December 18, 2026, a disposable arm64 Tart guest ran a staged Developer ID build of IrnBru from a793a647. The app CDHash stayed `6dc14a37940ab5a8ae02495ba32ed4b2d5e2cc43` across the upgrade and reboot. The test registered the app’s installer as a system LaunchDaemon and used a separately signed test helper built from the same sources. It exercised the update service and privileged XPC path directly. It did not click through Packages or the terminal install review.

| Check | Result |
| --- | --- |
| Original command | The installer published doctl 2.9.0-irnbru.4. A sandboxed `doctl account get --context work` using a synthetic session produced one review. The probe canceled it. |
| Invalid inputs | A truncated archive, stale replacement digest and incorrect expected CDHash were rejected. The original executable path and receipt stayed active. |
| Interrupted publication | Terminating the guest installer while a staging directory existed disrupted the reply. The public link still pointed at 2.9.0-irnbru.4 and `doctl version` worked. An inactive hidden staging directory remained on disk. |
| Independent retry | Live discovery, download and privileged publication installed 2.19.0-irnbru.1. The old path and code hash no longer qualified for credential access. Replaying the pin as a downgrade failed. |
| Restart and offline use | A restarted helper presented one review before reboot. After blocking github.com in the guest and rebooting, curl confirmed the block. The signed app’s `bru list` read the new receipt, `doctl version` ran, and the helper again presented one review. All three checks read the same saved rule revision. No provider credentials were used. |

The signed app remained fixed throughout. The later `bru outdated` display change was covered separately by Rust tests. Swift tests cover fresh selection, a same-upstream revision, rejection of incompatible metadata and offline fallback. Only doctl completed this full VM sequence.

## Reproduction

Build with `Scripts/build-app.sh --stage` and `Tests/Integration/test-keychain.sh --build-revocation-probe`. In a fresh VirtualMac guest, place the resulting Helper.app in the working directory with the reviewed baseline archive as `pin.tgz`, the live manifest as `doctl.json` and its archive as `doctl.tgz`. The tested SHA-256 values were `b77396acaa3ceaf6b496376ccc1643914d64e38c835e96dddd3b389c73f23ef4` and `921d172c7a9786aa3f333fd9d6dcb31cbc8a1788193e52870b882f448638b112` respectively.

Run `Helper.app/Contents/MacOS/Probe --disposable-guest --isotope-update MODE`. Use root in the guest for `seed`, `reject` and, after the upgrade, `rollback`. Run `before`, `upgrade` and `after` as separate GUI launch agents with the doctl approval and scripts Mach services, following the [Railway fixture](../../Tests/Integration/railway-ui.plist). Keep the same working directory and user across restarts. The upgrade expects discovery to match the downloaded manifest. Use only a disposable guest with an empty Keychain for this test.
