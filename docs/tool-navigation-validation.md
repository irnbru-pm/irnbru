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

## Visual review loop

The follow-up polish uses bounded, top-aligned content, grouped sections, and
technical-detail disclosures. SSH key actions are grouped into Add and Manage
menus; empty signing slots disable Copy Public Key. Selector labels remain
visible, decorative sidebar icons are excluded from accessibility, and section
backgrounds track the effective appearance. No authorization or storage code
changed.

Independent reviews began at 3/10 (visual) and 4.5/10 (usability). Render checks
caught and corrected bottom-aligned short pages, invisible disclosure labels,
and a long rule popup compressing its Edit Gate button. A second review scored
7–7.5/10; a further pass simplified SSH controls, narrowed the sidebar, and
tightened title spacing. The final visual review scored all five observed dark
pages 8/10 with no blocking visual defects. Release build and strict deep
signature validation pass; the 67 Swift tests pass.

The independent usability reviewer also scored the final candidate 8/10 after
checking sidebar arrow navigation and SSH disclosure expansion/collapse. The
signed final candidate also displayed a real SSH authentication request with
its full details and decision controls; Deny removed it and authentication
failed as expected. No credentials or policy settings were changed.

Remaining coverage: attempted edge resizing did not resize the window, so
minimum-size rendering is unverified. Full keyboard accessibility, VoiceOver,
and light appearance remain unchecked. Decorative icons still appear in the
accessibility snapshot despite being marked non-accessible; this remains a
minor accessibility follow-up.
