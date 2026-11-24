# Fly.io CLI

Install the Fly Isotope with `bru install fly`. Both `fly` and `flyctl` point to the signed installation. The first protected workflow is app status. The **Fly.io CLI** sidebar page lists enrolled apps and provides the standard execution rules and approval windows.

```sh
fly auth import --app my-app
fly status --app my-app
fly auth forget --app my-app
```

Import prompts for a Fly permission token with terminal echo disabled. A pipe is also supported. Use a token issued for the intended app and enter it at the prompt. Import looks up the app’s numeric ID with Fly, adds a read-only caveat for that ID, and sends the narrowed token to IrnBru for approval. The helper stores it in a dedicated Keychain service. A second import requires forgetting the existing entry first. Forgetting removes the local copy. The original token retains its existing permissions and lifetime at Fly.

Status uses Fly’s GraphQL and Machines clients and its status table renderer. The helper checks the installed generation, live command, app name, and launcher policy before releasing a token. The signed launcher starts its worker with a fixed environment and working directory. The managed path skips upstream config loading, file logging, token refresh, metrics, agent management and automatic updates. Its network transport permits the status requests to Fly’s production endpoints and rejects redirects.

This version supports the table form of status. JSON status returns full Machine objects upstream and needs separate review. Deploy, SSH, token printing, browser login, and other upstream commands are outside this first version. Existing Fly credentials stay with the existing installation. Check which binary your shell selects with `command -v fly`.

## Source and verification

The Apple Silicon macOS 27+ bundle is built from Fly CLI v0.5.16. The upstream Apple Silicon executable carried an ad-hoc linker signature and no Team ID. IrnBru pins the upstream source archive and signs its own launcher and worker, then verifies the archive digest and bundle code identity at installation. The app includes the local signed archive. [Upstream release](https://github.com/superfly/flyctl/releases/tag/v0.5.16) · [Source pin](../Isotopes/fly/upstream.json)

Run `python3 Isotopes/fly/prepare.py` for the signed build and Go fixture tests. Those tests verify app-only read attenuation, status rendering, endpoint and redirect restrictions, and rejected arguments. Swift tests cover command binding and alias installation and removal.

A live test of `0.5.16-irnbru.1` against an empty Fly app on 2026-11-24 verified enrollment and removal. After removal, `fly status` asked for enrollment again. **Managed status failed before rendering the table.** Stock flyctl displayed the app. With the original app deploy token, both the GraphQL app lookup and the Machines list succeeded. After adding the same app-specific read caveat used by the Isotope, Fly rejected `GetAppCompact` and still returned HTTP 200 for the Machines list. The fixture tests do not cover Fly’s live GraphQL authorization.
