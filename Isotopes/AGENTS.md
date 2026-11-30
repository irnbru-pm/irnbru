# Adding an Isotope

## Source and maintenance

- Fork the upstream CLI into the **irnbru-pm** GitHub organization. Keep upstream history, track the upstream release tag, and maintain the integration on the fork’s `irnbru` branch. For a vendor-distributed SDK, keep the packaging recipe and adapter in an organization-owned repository and pin every vendor input by version and digest. See the existing AWS and gcloud layouts.
- Keep the patch small enough to review against each upstream release. Preserve upstream login, refresh, logout, account selection, and command behavior. Patch the credential storage interface and the launcher boundary. Keep unrelated fixes in separate commits.
- Register the fork in the release maintenance workflow. Review the full patch against the next upstream tag, run its tests, and bind the signed artifact to the reviewed commit. Publish immutable, revisioned releases and update the checked-in release pin and generated catalog. Follow the [builder workflow](../Docs/Isotopes/isotope-builder.md) and [distribution instructions](README.md).

## Credential storage

- Route saved credential lookup, creation, refresh, and deletion through the authenticated IrnBru helper. Only the helper has the Keychain access-group entitlement. Bind each request to the verified launcher, active signed installation, command, and account or profile. Use the existing approval flow.
- Register the service in `VaultStore.CredentialService`. Use a stable service identifier for the integration and a stable account key matching the upstream lookup scope. Preserve those identifiers across updates. Add a display mapping for the owner and profile in `CredentialInventory.swift`.
- New records, including imports, must honor both user settings for iCloud sync and access while locked. Read both sync classes. Refreshes and replacements preserve the existing item's attributes. Keep machine policy, approvals, and configuration in separate device-local stores.
- Show saved records on both the tool page and Settings → Secrets. Build the inventory from Keychain attributes only. Keep credential values out of UI metadata, logs, preferences, and upstream disk caches. Denied or failed helper reads must end the credential operation.
- Document supported login methods, account identity, and explicit caller-supplied token overrides in `Docs/Isotopes/`. Test login, refresh, account switching where supported, logout, refusal, and a retry. Check the signed package, both inventory views, sync and lock attributes, and rejection of unentitled readers. Use synthetic credentials for automated tests.
