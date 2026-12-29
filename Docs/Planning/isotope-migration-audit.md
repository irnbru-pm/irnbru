# Nine remaining CLI account migrations

On 29 December 2026 we checked a fresh, disposable clone of `pangolin-ready` before installing IrnBru. We compared IrnBru at `e25abf0e` with [Automic Vault at 8de374e8](https://github.com/automic-vault/automic-vault/tree/8de374e8/src/isotopes). This updates the [account migration plan](hardened-tool-account-migration.md).

**Start with Fly and Railway.** They exercise both a single token and a renewable session, have working package routes and have useful AV implementations. In parallel with that design work, resolve package identity for the two casks and the PostHog tap. Do not treat successful package installation as proof of account transfer.

## What the clone established

All nine stock CLIs have evidence of a login. Five match the current [saved-login checks](../../Sources/IrnBruApp/MigrationLogin.swift). Those checks help warn about a skipped tool. They do not enable import. The [review UI](../../Sources/IrnBruApp/CredentialMigrationReview.swift) and [helper](../../Sources/IrnBruHelper/Server.swift) currently offer imports only for GitHub, AWS and Google Cloud.

The table compares local metadata with the code. “Detected” is a prediction from those checks under the default paths. No provider requests, login refreshes, Keychain secret reads, decryption or cleanup were performed. The audit inspected receipts, file structures, Keychain item presence and sign-in markers. It did not establish that a session is still valid.

| Stock CLI | Detected | Observed source and scope | What to implement and prove |
|---|---|---|---|
| Fly 0.5.42 | Yes | One account token in `~/.fly/config.yml` | Validate with [FlyContext](../../Sources/IrnBruAuthorization/FlyContext.swift). Use the account-wide key. Preserve other YAML settings and verify the same identity with `flyctl auth whoami`. |
| Railway 5.91.2 | Yes | `~/.railway/config.json` has a user access/refresh pair and expiry. Legacy token empty. | Use the managed default record. Test OAuth and legacy forms independently. Keep user metadata and project links usable in the isolated config. Verify `railway whoami` and renewal. |
| Supabase 3.8.0 | No | Login Keychain has the Supabase CLI default item. No fallback token file. | Offer the default profile using metadata alone. Check both supported sources after approval, deduplicate identical records and stop on conflicting ones. Verify the managed profile and project access, including denial of Keychain access. |
| Firebase 16.0.1 | Yes | `~/.config/configstore/firebase-tools.json` has one user, access, refresh and ID tokens plus expiry. | Use the shared default login record. Test additional accounts, active selection, project aliases and refresh. Preserve unrelated configstore keys. Test persistence after restarting the worker. Leave Google ADC alone. |
| Vercel 69.10.0 | Yes | `~/Library/Application Support/com.vercel.cli/auth.json` contains a token, refresh token, expiry and cached user. | Use the worker’s global-directory identity and auth store. Confirm the destination path mapping with the packaged worker. Preserve team and project settings. Test `vercel whoami`, renewal and independent config directories. |
| DigitalOcean 2.20.0 | Yes | `~/Library/Application Support/doctl/config.yaml` has both a top-level access token and a default OAuth context with refresh data. | Group both halves by context. Verify issuer and endpoint against the managed client. Test default, named and PAT-only contexts. Check `doctl account get` and renewal before enabling removal of either half. |
| PostHog 1.3.4 | No | `~/Library/Application Support/hog/settings.json` describes a Keychain-backed OAuth project with a login ID. No credentials JSON. | Confirm the stock item mapping with synthetic fixtures. Bind to the reviewed Cloud origin and numeric project. Rebuild only necessary login metadata in `hog-irnbru`. Test shared login IDs, project selection, `hog whoami` and refresh. |
| Cloudflare 1.4.0 | No | One encrypted default profile under `~/Library/Preferences/cloudflare/config` with matching Keychain metadata. No plaintext profile. | Detect the encrypted profile. Establish a supported, consented transfer path and verify compatibility with [CloudflareContext](../../Sources/IrnBruAuthorization/CloudflareContext.swift). Otherwise offer managed login and retain the source. Test account, zone, scopes and refresh. Exclude Wrangler and cloudflared. |
| Azure 2.94.1 | No | One account plus access, ID and refresh entries in the MSAL cache. No selected subscription or completed-script marker. | Detect account metadata independently of subscriptions. Prove managed MSAL compatibility for AzureCloud, tenant selection and renewal. Include a no-subscription fixture and a multi-tenant fixture. Never clear a shared cache for a partial import. Keep service principals separate. |

The five logs or backup candidates found under the Azure and Fly directories had no matches in a limited check for recognizable token patterns. This does not establish that all secondary stores are clean. Retest after first use and refresh.

## Package prerequisites

Six receipts are Homebrew core formulae. The remaining three need explicit routes in [discovery](../../Sources/IrnBruApp/Onboarding.swift), [package mapping](../../Sources/IrnBruInstallation/ManagedPackage.swift) and [cleanup](../../Sources/IrnBruApp/HomebrewCleanup.swift).

- Map verified `homebrew/cask/azure-cli` and `homebrew/cask/vercel` receipts to their managed packages. Generalize the Google Cloud cask bookkeeping by prefix and source token. Keep unrelated casks unsupported.
- Map the verified `posthog/tap/hog` receipt to the managed PostHog CLI. A generic tap entry does not establish managed identity. Reject lookalike taps.
- Keep the original receipt identity separate from the managed name. Recheck it before any requested uninstall. Verify all nine entries in the picker and in the post-install review. Keep stock tools available where account transfer or recovery still depends on them. Preserve explicit Homebrew cleanup choices and warnings.

## What to reuse from AV

Paths below are relative to [AV’s Isotopes](https://github.com/automic-vault/automic-vault/tree/8de374e8/src/isotopes).

| AV reference | Reuse and limits |
|---|---|
| `hardeners/migrations/flyctl.rs` | Reuse field-level preservation cases. Add duplicate-key and ambiguous YAML tests. Use IrnBru’s helper and account key. |
| `hardeners/railway.rs` and `../cli/railway_credential.rs` | Reuse strict field validation, partial-state rejection and environment separation. Keep AV markers out of IrnBru. |
| `hardeners/supabase.rs` | Reuse file/Keychain coverage, distinct-token conflicts and cancellation tests. Use the existing IrnBru item-specific Keychain cleanup pattern. |
| `hardeners/migrations/doctl.rs` | Retain the refusal to flatten named contexts. Its default-token model misses the OAuth record on this clone. |
| `detectors/{azure_cli,cloudflare_cf,firebase_cli,vercel_cli}/mod.rs` | Reuse discovery cases including encrypted Cloudflare profiles, alternate locations and Azure cache types. Detection alone proves no transfer compatibility. No equivalent PostHog account importer was found. |

## Delivery and acceptance

1. **Discovery and review.** Add sanitized fixtures for all nine receipts and storage shapes. Distinguish missing, sign-in required, importable and unknown. The app shows account or context labels and sends only the selected identity to the helper. No Keychain prompt at discovery. Keep a retry path from the tool sidebar after onboarding.
2. **Fly and Railway.** Extend the existing helper approval and [verified cleanup](../../Sources/IrnBruAuthorization/HomebrewCredentialMigration.swift) flow. Re-read the approved source, validate the worker’s record, insert only if absent and verify readback. Accept identical retries. Preserve both copies on conflict. Keep removal separately approved and conditional on unchanged source and destination. Invalidate affected temporary approvals. Never call remote logout as cleanup.
3. **Supabase, Firebase and Vercel.** Exercise Keychain denial, multi-account storage and directory-scoped sessions. Extend [packaged-worker tests](../../Tests/Integration/test-cloud-workers.py) with synthetic stock fixtures. Shared records require whole-record verification. Confirm a fresh worker can read and renew the result before shipping cleanup.
4. **DigitalOcean, PostHog, Cloudflare and Azure.** Require dedicated tests for context pairs, shared project logins, encrypted profiles and MSAL respectively. Where a supported transfer is unavailable, offer fresh sign-in with cancellation and preserve the original. Show explicit remaining work.
5. **Release per provider.** Run keep, remove, cancel, interrupted retry, changed-source, denied access, conflicting destination and expired-session cases. Test linked files and unrelated accounts. Verify the correct identity and default context on a disposable account, then restart and recheck local files, caches, logs and original Keychain metadata. Check that the managed tool cannot silently fall back to stock storage. Use synthetic refresh fixtures first. Live refresh can rotate shared tokens across clones. A cloned disk is not an independent provider account.
