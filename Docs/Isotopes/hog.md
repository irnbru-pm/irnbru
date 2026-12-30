# PostHog CLI

Install the [PostHog CLI](https://posthog.com/docs/cli) with `bru install hog`. Open **PostHog CLI** in IrnBru to view saved projects and configure launcher rules for each one.

```sh
hog auth login --read-only
hog auth status
hog auth logout
```

Choose US or EU Cloud and approve the project in the browser. A script can start the login and finish with `hog auth login --wait` after approval. Use `hog auth add` to request more scopes. The nearest `posthog.json` selects the project. Use `hog auth logout --all` to remove every managed login. Revoke personal API keys separately in PostHog.

The signed launcher runs the bundled Bun CLI. The Rust symbol processor ships beside it. IrnBru stores OAuth access and refresh tokens or a saved personal API key under the Cloud origin and numeric project ID. The CLI keeps login metadata in `~/Library/Application Support/hog-irnbru`. A refusal stops the credential operation. No saved login falls back to a credentials file. Onboarding can [import a single Keychain-backed Cloud project](sign-out.md). For multiple projects, sign in to each one separately.

**Read Only** covers `hog auth status` and `hog whoami`, including JSON output. **Write Access** also covers credential use for logout. An authorized command can renew its OAuth token pair for the same project automatically. Other credential changes, including personal API key replacement, require approval. SQL, generic API calls, scope changes and unreviewed arguments require review unless policy denies them. Approval releases the saved record with its existing PostHog permissions. Use `--read-only` at login to limit the provider grant.

An explicit `HOG_PERSONAL_API_KEY` or a key supplied through `--dotenv-file` bypasses saved-login approval. The launcher forwards `HOG_HOST`, `HOG_PROJECT_ID` and `HOG_DOTENV_FILE`. Saved self-hosted logins, CI provider environment passthrough, disabled TLS checks, the setup wizard, legacy credential migration and self-upgrade are outside this build. Use `bru upgrade hog` for updates.

[Release pin](../../Isotopes/hog/release.json) · [Upstream](https://github.com/PostHog/hog) · [Packaged credential tests](../../Tests/Integration/test-cloud-workers.py)
