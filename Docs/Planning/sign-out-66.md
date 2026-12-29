# Migration sign-out verification · #66

On December 18, 2026 the GUI probe exercised the onboarding sheet from 60909ae6 in a disposable VirtualMac2,1 Tart guest running macOS 27.2 (26B123). The probe linked the testable app module, presented the sheet, and used the production command generator, pasteboard and Terminal launcher. The package installer was a counter so the test could detect early migration. No live accounts or real provider credentials were used.

- The selected tools reached sign-out before any install request. All sign-out controls started unchecked. The probe selected AWS, GitHub and Google Cloud, confirmed exact clipboard text and ran the commands in Terminal. The executable directory contained both a space and an apostrophe.
- The fixtures required a TTY. AWS cleared two simulated profile markers. GitHub returned an error. Google Cloud still ran. GitHub alone remained selected for retry. Continue sent exactly one migration request.
- A separate invocation of the generated script stopped on exit 130 before the next command. A missing CLI was disabled. Skip continued migration without changing the command log.
- ScreenCaptureKit captured the guest app’s sheet in light and dark appearances. The screenshots show synthetic paths. Provider behavior is documented in the [operator guide](../Isotopes/sign-out.md). This test does not establish remote revocation.

The [current probe](../../Tests/Integration/CredentialMigrationProbe.swift) exercises the credential review with simulated installation and no live accounts. To check the layout, build the test modules with `swift build --build-tests`. Link the probe on the development Mac with the same debug objects as the app tests.

```sh
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library \
  -package-name irnbru -I .build/debug \
  -Xcc -fmodule-map-file="$PWD/.build/out/Intermediates.noindex/GeneratedModuleMaps/CProcessInfo.modulemap" \
  Tests/Integration/CredentialMigrationProbe.swift .build/debug/ExecutableModules/IrnBruApp*testable.o \
  .build/debug/*.o -lbsm -o Build/CredentialMigrationProbe
```

Copy that executable and `.build/debug/IrnBru_IrnBruApp.bundle` to an empty working directory in the guest. Start the probe as a GUI launch agent with that working directory. Check for PASS and the migration, credentials and credentials-dark PNGs. Discard the guest after testing.
