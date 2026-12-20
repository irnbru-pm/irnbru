# Adding an Isotope

## Source and maintenance

- Fork the upstream CLI into the **irnbru-pm** GitHub organization. Keep upstream history, track the upstream release tag, and maintain the integration on the fork’s `irnbru` branch. For a vendor-distributed SDK, keep the packaging recipe and adapter in an organization-owned repository and pin every vendor input by version and digest. See the existing AWS and gcloud layouts.
- Keep the patch small enough to review against each upstream release. Preserve upstream login, refresh, logout, account selection, and command behavior. Patch the credential storage interface and the launcher boundary. Keep unrelated fixes in separate commits.
- Register the fork in the release maintenance workflow. Review the full patch against the next upstream tag, run its tests, and bind the signed artifact to the reviewed commit. Publish immutable, revisioned releases and update the checked-in release pin and generated catalog. Follow the [builder workflow](../Docs/Isotopes/isotope-builder.md) and [distribution instructions](README.md).
- Modifications *must* not change the CLI/UI. Our security improvements **must** be transparent.

## Credential storage

- Route saved credential lookup, creation, refresh, and deletion through the authenticated IrnBru helper. Only the helper has the Keychain access-group entitlement. Bind each request to the verified launcher, active signed installation, command, and account or profile. Use the existing approval flow.
- Register the service in `VaultStore.CredentialService`. Use a stable service identifier for the integration and a stable account key matching the upstream lookup scope. Preserve those identifiers across updates. Add a display mapping for the owner and profile in `CredentialInventory.swift`.
- New records, including imports, must honor both user settings for iCloud sync and access while locked. Read both sync classes. Refreshes and replacements preserve the existing item's attributes. Keep machine policy, approvals, and configuration in separate device-local stores.
- Show saved records on the tool page. Build the inventory from Keychain attributes only. Keep credential values out of UI metadata, logs, preferences, and upstream disk caches. Denied or failed helper reads must end the credential operation.
- Document supported login methods, account identity, and explicit caller-supplied token overrides in `Docs/Isotopes/`. Test login, refresh, account switching where supported, logout, refusal, and a retry. Check the signed package, the tool’s credential inventory, sync and lock attributes, and rejection of unentitled readers. Use synthetic credentials for automated tests.

## Credential release and access levels

An access level controls when IrnBru can release a saved credential to an invocation automatically. A CLI that receives an OAuth token can exercise the permissions its provider granted to that token. Calling a command Read Only does not narrow those permissions at the provider. Where the provider supports a narrower credential, document exactly what the helper releases. For example, AWS normally issues temporary credentials for the selected profile and role chain.

| Execution Control level | Credential use covered by the level |
| --- | --- |
| Approval Required | No automatic use under the launcher rule. |
| Read Only | Recognized reads, such as the exact `supabase projects list` invocation. This is the initial isotope default for an admitted launcher. |
| Local Write | Recognized reads and local changes. GitHub CLI exposes this intermediate level. |
| Write Access | Recognized reads, local writes and mutations, such as Fly’s plain `deploy`. |
| Secret Disclosure | All recognized operations, including commands that return reusable secrets, such as `doctl auth token`. AWS calls this level **Elevated Secret Application**. |
| Unknown | An unclassified invocation requires review or is denied by policy. Even Secret Disclosure grants no automatic access to Unknown through the launcher rule. |

The UI has independent allow and deny boundaries. For credential use, a matching deny takes precedence. Requests between the boundaries go to review. Save, refresh-write and delete are separate credential operations and require approval even when the command qualifies for automatic use. The helper owns any reuse of a scoped two-minute approval. [Policy types](../Sources/IrnBruAuthorization/PolicyTypes.swift) · [Per-tool UI levels](../Sources/IrnBruAuthorization/GatePolicyPresentation.swift) · [Gate evaluation](../Sources/IrnBruAuthorization/GateConfiguration.swift)

### Implementing a new isotope

1. **In the fork**, patch the upstream credential adapter at the point it actually needs the saved record. Send the operation and account or profile context through the signed launcher’s private channel. Keep help and local commands that need no credential off this path. Propagate denials and failures to the CLI. For replacement or deletion, carry the expected prior record or revision required by the adapter protocol.
2. **In the menu helper**, authenticate the requesting process, verify the active signed package and capture its live arguments and launcher ancestry. Validate the tool-specific context and derive the Keychain account. Classify the verified invocation in the helper. The fork supplies context; it has no authority to declare itself Read Only. The privileged installer verifies and activates packages. Runtime credential decisions belong to the menu helper. [OAuth service](../Sources/IrnBruHelper/OAuthService.swift) · [Credential request construction](../Sources/IrnBruAuthorization/RequestLedger.swift)
3. **Classify only command shapes you have reviewed.** Include flags, output modes and destinations that can change the effect. For example, a numeric limit preserves the Read Only classification of `gcloud projects list`. An unreviewed flag routes to Unknown. Classify credential export as disclosure even when it makes no remote change. Route unsupported shapes to Unknown and reject malformed or inconsistent identity evidence. [Cloud classifiers](../Sources/IrnBruAuthorization/CloudCommandPolicy.swift) · [Google Cloud example](../Docs/Isotopes/gcloud.md)
4. **Use the shared approval path.** Submit the operation, verified evidence, credential identity and classifier context to `ToolApprovals`. Let the helper evaluate the applicable launcher rule, script permissions and approval window. Wait for the helper’s decision without a deadline, including in upstream keyring wrappers. Fail on disconnect and respect cancellation. Revalidate the live request, active installation and expected credential before fulfilling it. Return the approved result only to the requesting invocation. [Approval and fulfillment](../Sources/IrnBruHelper/ToolApprovals.swift)
5. **Test both sides.** In the fork, exercise the actual upstream command through its adapter, including denial. In IrnBru, test one exact invocation per supported class, a near miss with different flags, Unknown at the highest allow level, explicit deny, and save/delete under an automatic-use rule. Exercise a changed credential or installation while approval is pending and verify that the stale request fails. [Classifier tests](../Tests/IrnBruAuthorizationTests/CloudSessionTests.swift) · [Gate tests](../Tests/IrnBruAuthorizationTests/GateConfigurationTests.swift)

### Reviewing Unknown classifications

Start with the commands in the Isotope’s getting-started guide, the packaged CLI’s help examples and a typical scripted workflow. Exercise the arguments people actually use together, including output format, pagination, project selection, documented aliases and short flags. Include a resume or verification step when reviewing a release workflow.

For each Unknown, identify what the command reads, changes or reveals. If the arguments select a resource, page or presentation and the effect is understood, teach the classifier that form at the underlying operation’s level. Check which fields the output includes. A JSON view that returns a token needs disclosure even when a table for the same command masks it. Keep the rule tied to the reviewed command and test a neighboring invocation that changes the effect or the destination.

When the effect cannot be established, record the recognized command and the reason for review in Authorization History. Give the user a concrete correction when one is known, or identify the policy control that made the decision. Use fixed command and option names in diagnostics so values, paths and credential material stay private.
