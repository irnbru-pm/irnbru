# Building and checking the deployment CLIs

Vercel, Firebase, Supabase and Railway use upstream login handlers with a patched credential store. Each sidebar page has a copyable login command, a list of stored credential profiles and the standard execution controls. The helper’s ordinary approval window identifies the launcher, command and profile.

Each signed launcher starts a fixed worker with a private socket pair. The worker asks to use, save or delete a profile. The launcher forwards the request to its tool-specific XPC endpoint only from a protected installation path. The helper verifies the launcher signature, process identity, active installation and pinned code hash before applying policy. A save or delete includes the previously observed value. The helper rechecks that value before committing an approval. CLI arguments that may include authorization codes or tokens are redacted in the approval UI.

The app pins the fork commit and integration version for each tool. Its build fetches the exact commit, invokes that fork’s packaging script, verifies the signed app bundle, and embeds the archive digest and launcher code hash. The installer checks the pinned archive before publishing it. Vercel and Firebase bundle Node, Supabase bundles Bun, and Railway builds from Cargo.lock. [Source pins](../Isotopes/cloud/forks.json) · [Release builder](isotope-builder.md)

From the IrnBru checkout, build a signed staged app and exercise the packaged workers with a disposable home and broker.

```sh
Scripts/build-app.sh --stage
python3 Scripts/test-cloud-workers.py Isotopes/{vercel,firebase,supabase,railway}/build/*.tgz
```

For an installed end-to-end check, launch the staged build through the normal deployment workflow, install each tool in Packages, then follow its login and identity commands. In Execution Control set Unknown to Approval Required. Confirm that denying a credential request fails the command. Retry, approve once and check the provider response. Log out and refresh the sidebar to check removal. The disposable broker checks can run without provider accounts. [Vercel](vercel.md) · [Firebase](firebase.md) · [Supabase](supabase.md) · [Railway](railway.md)
