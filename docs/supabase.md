# Supabase CLI

Install `supabase` in Packages and open **Supabase CLI** in the sidebar.

```sh
supabase login
supabase projects list
supabase logout
```

The CLI opens Supabase in the browser and prompts for the verification code. For a remote shell, `supabase login --no-browser` prints the URL. The standard `--token`, `SUPABASE_ACCESS_TOKEN` and piped-input login routes are available. A project is optional.

The fork patches the CLI’s credential service, including the profile lookup used by SSO commands. The helper keeps one personal access token per profile. Stored sessions are restricted to the production Management API. The profile name can remain in the normal local config. Project database passwords continue to use upstream storage. They have a different lifecycle from Management API login tokens.

The signed launcher starts a bundled Bun executable. The exact `supabase projects list` invocation is classified Read Only. Extra flags and other unclassified commands go through Unknown. Saving or deleting a credential has its own approval. [Fork](https://github.com/irnbru-pm/supabase-cli/tree/irnbru) · [Supabase CLI](https://supabase.com/docs/reference/cli) · [Build and verification](cloud-deployment-isotopes.md)
