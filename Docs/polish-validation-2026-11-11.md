# Local polish validation — November 11, 2026

Installed the signed build at /Applications/IrnBru.app.

- Replaced visible AV5 product naming in tool pages, approval reasons and CLI
  service errors. Internal signing identities, Keychain names, storage paths and
  protocol fields are unchanged. Automic Vault remains the Isotope source name;
  AV4 remains the distinct import source.
- Installer connection failures now identify Packages → Enable / Update Installer
  while retaining the underlying error. Timeouts advise refreshing inventory
  before retrying because publication may have completed.
- CLI help describes supported commands and bottle limitations. README links the
  current compatibility guide rather than repeating superseded launch plans.
- Full Swift suite passed (116 tests). Signed Rust CLI smoke passed: help/version,
  prefix, Isotope and ordinary resolution, invalid-name rejection, unsupported
  uninstall rejection and installed inventory. Deep/strict code signature
  verification passed.
- Live UI verified package refresh, keyboard sidebar navigation, script disclosure
  expanded/collapsed accessibility state, updated AWS credential copy, labelled
  policy sliders, and sidebar collapse/re-expansion. No credentials or policies
  were changed and no packages were upgraded.
- Installer replacement required administrator authentication because the AWS
  launcher's error-copy change changes its signed digest and reviewed catalog.
  Registered the updated installer and verified inventory recovered.

The accessibility tree and screenshots are not a full VoiceOver audit. Attempts
to resize the window and activate VoiceOver through the available UI automation
did not produce a verifiable resize or VoiceOver session. Minimum-size layouts,
display scaling and spoken navigation therefore remain open release checks.
The current-size layout and collapsed-sidebar layout were inspected successfully.

The signed CLI in the app has the updated help. An existing protected bru payload
in /opt/bru is not replaced by the app build; the separate CLI setup script refreshed that client
at the time of validation. Installed AWS remains unchanged and may show an integration update.
