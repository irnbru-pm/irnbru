# Supabase CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | An IrnBru-signed launcher and a patched Supabase CLI compiled with Bun. |
| Upstream signature | Supabase’s 3.4.0 Apple Silicon executable in `supabase_3.4.0_darwin_arm64.tar.gz` has an ad hoc signature, with no Developer ID team. [Upstream artifact](https://github.com/supabase/cli/releases/tag/v3.4.0) |
| Why this integration | The fork replaces the Management API token’s keyring and file fallback paths with per-profile helper requests. This preserves browser and token login while applying policy to each saved session. |

Install `supabase` in Packages and open **Supabase CLI** in the sidebar.

```sh
supabase login
supabase projects list
supabase logout
```

The CLI opens Supabase in the browser and prompts for the verification code. For a remote shell, `supabase login --no-browser` prints the URL. The standard `--token`, `SUPABASE_ACCESS_TOKEN` and piped-input login routes are available. A project is optional.

The fork patches the CLI’s credential service, including the profile lookup used by SSO commands. The helper keeps one personal access token per profile. Stored sessions are restricted to the production Management API. The profile name can remain in the normal local config. Project database passwords continue to use upstream storage. They have a different lifecycle from Management API login tokens.

The signed launcher starts a bundled Bun executable. Saving or deleting a credential has its own approval. [Fork](https://github.com/irnbru-pm/supabase-cli/tree/irnbru) · [Supabase CLI](https://supabase.com/docs/reference/cli) · [Build and verification](cloud-deployment-isotopes.md)

When switching from an unmanaged installation, review the old token in **Remove Exposed Credentials**. IrnBru checks `~/.supabase/access-token` and an absolute `SUPABASE_HOME` directory if the app inherits it. Check relative or shell-only overrides separately.

## Credential access levels

Rules and temporary grants apply to a profile. A timed write approval can cover a deployment to another project under that profile. Choose **Allow Once** to review each deployment separately. A temporary disclosure approval requires matching arguments, so changing an explicit project reference for API keys prompts again. Implicit project selection does not create a separate grant boundary.

Saving or deleting the token ends that profile’s temporary grants. Other profiles and saved rules are unaffected. An explicit `--profile work.yaml` can make an otherwise recognized command Unknown and require review.

| Level | Examples |
| --- | --- |
| Read Only | List projects, organizations, or functions. The secrets list shows names and digests. |
| Write Access | Push migrations, deploy or delete a function, or update secrets. |
| Secret Disclosure | Retrieve project API keys or request local status containing connection details. |

Unclassified requests use **Unknown** and require review unless denied. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/CloudCommandPolicy.swift)
