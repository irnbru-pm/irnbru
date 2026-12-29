# Bring existing CLI accounts into IrnBru

> [Current onboarding coverage](../Isotopes/sign-out.md) includes AWS, GitHub and Google Cloud. This plan also describes future integrations.

See the [nine-tool Pangolin audit and rollout order](isotope-migration-audit.md) for updated findings and implementation priorities.

A user who installs a hardened tool should be able to keep working as the same account, in the same project or context, without looking up a token. Use the existing **Migrate Credentials** step. Aim for one deliberate **Migrate** action per tool and zero password prompts wherever the source supports an authorized noninteractive import. Keeping a usable login and retiring the exposed local copy are separate outcomes. Show both.

## What the user sees

1. Discover configured hosts, accounts and contexts from metadata. Opening setup must never trigger a Keychain dialog. Offer migration only for installed Isotopes that can use what they import.
2. Show what will move, including inactive accounts and named contexts. Identify any records that need a fresh sign-in or belong to a different consumer. A user can skip a tool and come back later.
3. On **Migrate**, keep the existing IrnBru authentication policy. Import locally, through the helper, into the same store and format the hardened worker uses for a normal login. Prefer an existing provider-supported transfer or a readable stock configuration. If the source requires system approval, identify the requesting app and explain the read before macOS presents it. Cancellation leaves setup usable.
4. Once the protected copy is verified, offer **Remove original** or **Keep original**. Name the affected account and explain that the stock CLI may lose local access. Remove only the selected local credential. Remote logout or revocation can invalidate the protected copy too.
5. Report the actual result per account, for example **Imported · original removed**, **Imported · original retained**, or **Sign-in needed**. On a partial import, show which accounts remain and allow retry.

## GitHub CLI comes first

The reported first-run case has a stock Keychain login that works in Terminal while migration presents an IrnBru Helper password dialog. The product target is that a stock login transfers without a redundant password prompt wherever supported. The current direct helper read can prompt. Prompt-free transfer for that case is an open implementation decision and needs a signed-app test on a fresh Mac user or VM.

Cover host defaults, named accounts, enterprise hosts, file-backed logins, and refreshable sessions. Preserve which account is active. One access token cannot stand in for an entire refreshable session. Before cleanup, verify the imported account mapping and the protected data for each source record. Track the original item individually so cleanup of one account cannot remove another account on the same host. Existing cleanup handles plaintext configuration only. Extend it to verified original Keychain items with the user's consent.

## Coverage by tool

Use the reviewed Automic Vault revision as a baseline. Where it supports fewer accounts than IrnBru or has only a detector, test against the stock CLI and its managed worker before promising import. [Automic Vault hardeners](https://github.com/automic-vault/automic-vault/tree/988aa3a/src/isotopes/hardeners)

| Tool | Planned scope and acceptance condition |
| --- | --- |
| AWS CLI | Preserve existing named-profile import, role chains and default selection. Inventory SSO and console-login sessions separately. Verify each supported profile resolves to its original account. Identify sessions that need renewal. |
| Google Cloud CLI | Keep the existing user OAuth database import. Verify active account, project selection and refresh. Report ADC, federation, service-account and custom-config coverage explicitly. ADC may serve other applications. [Existing scope](../Isotopes/gcloud.md) |
| Fly | Port the stock config account-token import. Verify managed account identity, preserve unrelated YAML settings and offer removal of the imported field. |
| Railway | Port complete legacy and OAuth sessions for each supported environment and host. Preserve project links. A partial session or an unfamiliar format must leave its source intact. |
| DigitalOcean | Handle access and refresh data together for each context. The predecessor’s default-token importer covers only part of the current format. |
| Supabase | Check both legacy file and Keychain storage against the pinned stock version. Preserve project links. The predecessor documents a possible system prompt. Verify both successful import and cancellation. |
| Azure CLI | Determine which MSAL cache records the managed CLI can consume. Verify tenant, subscription selection and refresh with a multi-account fixture before offering cleanup of a shared cache. |
| Cloudflare CLI | Match the pinned cf client's session format and account selection. Verify account and zone access. Keep Wrangler and cloudflared credentials outside this tool's import. |
| Firebase CLI | Verify multi-account login and project aliases. Check login refresh with the managed worker before retiring any source entry. The predecessor retired its importer after encountering persistence issues. |
| Vercel CLI | Check the stock session format, team selection and project links. Verify a managed read and session renewal where applicable before cleanup. |
| PostHog CLI | Match login metadata to the correct Cloud origin and project. Verify project selection and shared login handling before removing an original. |
| Keyring | There is no provider login. If entry transfer is added, let the user select an explicit service/account pair and authorize it through its source backend. |

SSH Agent and GPG Signing are integrations with separate enrollment flows. The account migration picker covers the hardened CLI packages. [Isotope inventory](../Isotopes/README.md)

## Verification and rollout

- Add fixtures for multiple accounts, an identical destination, a conflicting destination, partial credentials, denied access and an interrupted import. Re-running must reuse identical records and preserve both sides of a conflict.
- Recheck the source immediately before removal. If the stock tool rotated the credential or changed its config, keep the newer source and report the conflict. Preserve file permissions, unrelated fields and project metadata.
- Exercise the signed helper and managed CLI in a disposable VM. For each supported source, record the number and owner of prompts during discovery, import and cleanup. Check account identity with a harmless authenticated read, verify the default selection, and test refresh for renewable sessions. Use synthetic or disposable credentials throughout.
- Follow the [Pangolin rollout order](isotope-migration-audit.md#delivery-and-acceptance), starting with Fly and Railway. Enable **Migrate** per tool when the signed end-to-end test passes. An unsupported session should get a specific sign-in instruction and remain available to the stock CLI.

## Follow-up for exposed originals

Keep an optional credential review separate from onboarding. A future `bru scan` or an Automic Vault review could explain which tools still have unprotected local logins, where to change the relevant settings and how to rotate credentials with each provider. Report findings locally without displaying secret values. A review should never sign anyone out or remove files on its own.

If Automic Vault provides the review, keep its role as an IrnBru secret store optional. Users should be able to review their setup while continuing to use IrnBru’s Keychain storage.
