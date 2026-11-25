# Vercel CLI

Install `vercel` in Packages, open **Vercel CLI** in the sidebar, then run the command shown under Credentials.

```sh
vercel login
vercel whoami
vercel logout
```

Login displays Vercel’s device verification URL and code. Complete the browser flow and return to the same terminal. Vercel polls for the result. The `vc` alias points to the same signed installation. An existing project or deployment is optional.

The fork patches the shared `@vercel/cli-auth` store. Login, token refresh and logout operate on the helper’s Keychain record. Each global config directory has its own record, identified by a hash of its auth config path. Existing unmanaged credentials require a fresh login. Explicit `--token` and `VERCEL_TOKEN` invocations use the caller’s credential. Saved sessions require the official Vercel API URL.

The signed launcher runs the bundled Node interpreter with a fixed copy of the CLI entry point. IrnBru handles package updates. The release builder follows stable `vercel@X.Y.Z` tags in the upstream monorepo. Other packages in the monorepo have independent release numbers. The current pin is 58.4.4, behind the npm distribution.

Commands requesting a saved session, including `whoami`, use the Unknown column unless explicitly classified. Review the launcher and operation on the sidebar. [Fork](https://github.com/irnbru-pm/vercel/tree/irnbru) · [Vercel CLI](https://vercel.com/docs/cli) · [Build and verification](cloud-deployment-isotopes.md)
