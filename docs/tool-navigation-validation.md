# Tool navigation — 2026-11-06

The AppKit main window now presents GitHub CLI, AWS CLI, SSH Agent, and GPG
Signing in a native sidebar. General contains login startup, the existing
machine-wide Touch ID preference, the automatic-update default, and helper
connection/recovery controls. The original view owners and authorization
callbacks remain in place. Selection persists as a presentation preference.

Approval Details selects the relevant tool through the authenticated helper/app
XPC connection, including when the UI connects after the helper requests it.
This event only navigates; it grants no authority. Empty approval lists use a
compact label; pending requests retain their details and decision controls.

Verified in the signed app:

- All four tool pages; sidebar arrow-key navigation; Settings with Command-comma.
- Selection restoration after restarting the app.
- Existing SSH/AWS credentials and approval settings remain visible.
- SSH notification Details opens SSH from General. Deny fails authentication,
  then removes the pending controls and displays the empty state.
- GPG generation form accepts text and Tab navigation; canceled without saving.
- Release build, strict deep signature validation, and all 67 Swift tests pass.

Light appearance, increased contrast, VoiceOver narration, and minimum-size
window resizing have not yet been manually exercised. Relay work remains deferred.
