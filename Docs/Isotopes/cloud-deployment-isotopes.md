# Building and checking the deployment CLIs

Vercel, Firebase, Supabase and Railway use upstream login handlers with a patched credential store. Each sidebar page has a copyable login command, a list of stored credential profiles and the standard execution controls. The helper’s ordinary approval window identifies the launcher, command and profile.

Each signed launcher starts a fixed worker with a private socket pair. The worker asks to use, save or delete a profile. The launcher forwards the request to its tool-specific XPC endpoint only from a protected installation path. The helper verifies the launcher signature, process identity, active installation and code hash from the active receipt before applying policy. A save or delete includes the previously observed value. The helper rechecks that value before committing an approval. CLI arguments that may include authorization codes or tokens are redacted in the approval UI.

The helper downloads each signed archive from its pinned GitHub release at installation. The privileged installer verifies the archive digest, bundle signature and launcher code hash before publishing it. Vercel and Firebase bundle Node, Supabase bundles Bun, and Railway builds from Cargo.lock. [Release pins](../../Isotopes/README.md) · [Release builder](isotope-builder.md)

The release builder runs the worker tests against the signed archive with a disposable home and broker before pushing the release branch or tag. To run the same tests on downloaded archives, pass them to the test script.

```sh
python3 Tests/Integration/test-cloud-workers.py Build/release-verification/{vercel,firebase,supabase,railway}/*.tar.gz
```

For an installed end-to-end check, launch the staged build through the normal deployment workflow, install each tool in Packages, then follow its login and identity commands. In Execution Control set Unknown to Approval Required. Confirm that denying a credential request fails the command. Retry, approve once and check the provider response. Log out and refresh the sidebar to check removal. The disposable broker checks can run without provider accounts. [Vercel](vercel.md) · [Firebase](firebase.md) · [Supabase](supabase.md) · [Railway](railway.md)
