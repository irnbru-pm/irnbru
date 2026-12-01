# irnbru stage two: protected jq installation

Completed locally November 10, 2026. [ADR 0024](../ADRs/0024-reviewed-jq-bottle-generation.md)
records the sealed-catalog and publication boundary.

## Delivered

- Build-time preparation reuses the pinned irnbru resolver, bottle policy and
  checksum-verifying extractor. The resolved jq/oniguruma candidate must match
  `Tools/PackagePlan/jq-plan.json`; hooks and new dependencies are refused.
- The reviewed runtime contains jq 1.8.2, libjq, oniguruma 6.9.10's libonig,
  both license notices, the jq manual and bottle provenance. Libraries resolve
  inside the generation using `@loader_path`; no shared Homebrew `opt` links.
- The signed app seals the prepared bytes; the root publisher independently
  verifies the compiled manifest digest and every file before activation.
- The jq Tools page shows installation coverage only. Its review binds the exact
  candidate, and the helper applies the existing per-Mac authentication setting.
  The page offers installer enable/update when the old service is incompatible.
- Initial publication uses `/opt/av/av5/bottles/<digest>` and exposes
  `/opt/av/av5/bin/jq`. Existing gh, AWS, SSH, GPG and Blessed Script behavior is
  retained. There is no new jq credential or Execution Gate.

## Evidence

- Rust planner tests passed (4); build-time preparation downloaded and verified
  both pinned bottles, refused hooks, checked dylib paths and architectures,
  re-signed relocated Mach-O files, and ran arithmetic/regex assertions.
- Swift tests passed (88 total: 34 installation, 7 core, 47 authorization).
  New publication tests cover candidate and payload substitution, symlink escape,
  command conflicts, protected file modes, replacement refusal, concurrent
  installation, retry after incomplete preparation, and reuse of a retained
  generation after interrupted activation.
- Release build and Developer ID signing passed; `codesign --verify --strict
  --deep` passed on the staged app. The updated installer was registered through
  the app's normal control.
- Live UI Cancel left jq uninstalled. Confirm installed jq and refreshed the
  page to Installed; the install button became disabled.
- The installed `/opt/av/av5/bin/jq -n '2 + 2'` returned `4`; regex matching
  returned `true`. All seven published files were root-owned with exact expected
  modes, and opening each for writing as the ordinary user raised PermissionError.
- `Scripts/test-installer-ipc.sh` passed: unauthorized clients rejected, invalid
  gh/AWS inputs and stale AWS updates refused, removal still refused, jq state
  readable by the authenticated helper and invalid jq candidate refused.

Validated generation:
`cfa756e708c29b861194b8c90e2236940d7a2702a6dcb1a34285bd099b2efd8c`.

## Limits

This is a reviewed jq runtime assembled from bottles, not a general Homebrew
installer or development-library distribution. Preparation happens while building
the app; installed apps do not fetch arbitrary bottle plans. New versions require
reviewing the pinned plan and rebuilding the sealed catalog.

No live daemon-kill injection, successful Touch ID hardware check, or cold-machine
bootstrap was performed. Crash-boundary behavior is covered by filesystem tests;
the user's existing authentication setting was not changed. Published generations
are retained, including complete candidates left before activation. Private
incomplete staging can remain after failures.

Updates, removal and cleanup remain disabled for jq. The next integration stage
is putting gh on the same package lifecycle; this stage does not claim that work
is complete.
