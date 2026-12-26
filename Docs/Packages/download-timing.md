# Core bottle download timing

The installer scheduled four downloads even though the streaming client had
50 permits. Increasing the window alone did poorly in the first live trial.
We then tested HTTP/1.1 for registry streams, so concurrent responses use
independent connections. In a sample of the 25-package run the worker had
two established sockets with the original transport and up to 46 with the
new one. Socket counts include registry authorization, redirects and idle
connections. They are not counts of active downloads.

The worker now considers an upgrade for prefetch when only an older version
exists. It still defers to receipt checks for an existing target generation.
The 50-slot window includes completed results waiting for dependencies.
A slow early package can still delay the next window. Each stream still
feeds its own bounded extractor and verifies the archive digest. Public
vendor downloads retain their existing HTTPS client.

## Observed time in seconds, excluding approval wait

| Workload | Four slots | 50 slots with HTTP/1.1 |
| --- | ---: | ---: |
| hello | 1.73 | 1.65 |
| ImageMagick and dependencies | 24.73 | 9.23 |
| 25 roots | 19.08 | 10.00 |
| 32 roots, 50 packages | 57.54 | 32.12 |

The first three rows report medians of two controls and three HTTP/1.1
trials. The latter include two runs before the upgrade eligibility edit,
which does not affect these clean installs. The full batch ran once per
variant. Guest traffic differed (170 MB vs 134 MB), so this last pair
does not isolate the contribution of concurrency. The two 25-root
controls received about 61 MB each, as did all three candidates.
The median receive span fell from 13.41 to 4.69 seconds for that batch.

## Procedure

[Measurements](download-timing.csv) use the signed release app, helper and
CLI in fresh clones of one macOS 27.2 Tart guest. The control used the same
app and installer as the first candidate with the original signed worker
and a regenerated launchd fingerprint. The guest checked the running
installer generation before each run. Each timed command used live registry
downloads. No two measured commands ran together.

The driver used the Tart timing scripts from the local benchmark branch
(`codex/tart-homebrew-timing`, commit `03aca5ba`). Run `trial.py` with bru install for hello, imagemagick,
then the 25 roots below. Use a fresh clone for each series. For the full
test, start clean and request the same roots plus hello, lazygit, watchexec,
gitleaks, gdu, glow and imagemagick in one command. Expect 50 packages in
the guest review window including dependencies.

```sh
bru install tree sl figlet fd fzf hyperfine tokei zoxide just dust duf bottom btop \
  xh yq shfmt sd hexyl starship gum p7zip mcfly fnm ninja scc
```

The CSV distinguishes the four-slot control, a 50-slot trial with the
original HTTP settings, two HTTP/1.1 runs, and the final build with
upgrade prefetch. The separate upgrade used the guest's archived November
Homebrew metadata to install Logswan 2.1.17 before returning to live
metadata for 2.1.18. Only Logswan changed. This checks correctness, not
multi-package upgrade speed.

Wall time includes approval. Adjusted time subtracts the interval from
the CLI approval notice to resumed preparation. Preparation ends at the
installer verification message and includes download, extraction and
relocation. The receive span is the middle 98% of guest network bytes,
sampled about every 100 ms. It overlaps other phases, includes unrelated
traffic and is too noisy for small packages. All recorded commands must
exit successfully, pass inventory checks and produce matching changed
package paths across variants. Network conditions varied. These are small
samples, not a general speed guarantee.
