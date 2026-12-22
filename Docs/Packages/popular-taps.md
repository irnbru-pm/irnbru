# Third-party tap compatibility on Apple Silicon

The [pinned cohort](../../Tests/Fixtures/tap-cohort.json) includes the original 24 formulae and two migration fixtures, `cig` and `swift-sh`. The cutover compares the generic runner with the released worker at identical tap commits. The comparison covers paths, file hashes, executable bits and symlink destinations. Launchers and completions that contain the package’s absolute opt path use the qualified store name.

Run `Scripts/check-tap-runner --fixture-pins` for the pinned cohort and `Scripts/check-tap-runner` for current tap heads. Use `--worker` to select a local build. After building the Swift tests, add `--verify-publication` to seal each staged package and exercise the helper’s publication code in a disposable store. The checker prints the command to resume its recorded run. A preparation failure produces a failed result.

Twenty-two of the 24 pinned formulae matched the staged-file baseline and passed disposable publication. Six completions and two launchers embed the qualified opt path. All other staged entries matched exactly.

At the cutover pins Enos attempts to start a gRPC listener during completion generation. OMP attempts to extract and load a native addon. Their installs stop at the sandbox boundary.
