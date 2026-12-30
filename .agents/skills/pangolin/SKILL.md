---
name: pangolin
description: Run IrnBru in a fresh local Pangolin Tart VM. Use for requests to run the Pangolin image, reclone for onboarding tests, or prune old test images and install the new build.
---

From the IrnBru checkout run `.agents/skills/pangolin/scripts/run`. Wait for the guest verification and launch before reporting success.

- Default to `pangolin-ready`, which carries local test logins. Use `--clean` for the signed-out `pangolin-clean` image. Keep credentials in the guest.
- Add `--prune` only when asked to prune or discard previous test images. This shuts down running timestamped Pangolin test VMs and deletes those clones. For a request to preserve specific clones, omit the flag and handle the explicitly requested subset separately.
- The script stages the current working tree, including local edits. It needs a stopped local baseline, Tart, and the normal signing setup for `Scripts/build-app.sh --stage`. Leave onboarding for the user.
- Report the VM name, revision, app version and verification result. The independent GitHub latest DMG in guest Downloads may differ from the local build in Applications. Mention any download warning separately.

If boot fails, inspect the VM log printed by the script and `tart get` for that clone. Never start a baseline directly or use a global Tart prune.
