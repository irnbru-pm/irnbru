# Historical architecture decisions

Use the [current decision index](../../adr/README.md) for product behavior. These records retain their original numbers so implementation plans and dated validation reports can cite what was decided at the time. Some proposals never shipped.

## Predecessor scope and proposals

Proposed npm protections and general execution control predate the current distribution and approval boundaries.

- [0001 · immutable installations](0001-immutable-installations.md)
- [0002 · execution approval limits](0002-execution-approval-limits.md)
- [0003 · initial approval windows](0003-initial-approval-windows.md)
- [0004 · sandbox installation scripts](0004-sandbox-installation-scripts.md)
- [0005 · minimal isotope patches](0005-minimal-isotope-patches.md)
- [0006 · protected npm cache](0006-protected-npm-cache.md)
- [0007 · separate installation and execution policies](0007-separate-installation-and-execution-policies.md)
- [0008 · focus on credential use and installation integrity](0008-focus-on-credential-use-and-installation-integrity.md)
- [0009 · av5 launch scope](0009-av5-launch-scope.md)

## Process roles, identities and early integrations

These records explain the former identities, early custody choices, default-only AWS import and transition to the integrated runner.

- [0011 · remove persistent authorization history](0011-remove-persistent-authorization-history.md)
- [0012 · protected catalog installation ownership](0012-protected-catalog-installation-ownership.md)
- [0013 · stage one process and ipc boundaries](0013-stage-one-process-and-ipc-boundaries.md)
- [0014 · stage two install only authority](0014-stage-two-install-only-authority.md)
- [0015 · av5 private credential custody](0015-av5-private-credential-custody.md)
- [0016 · immutable generation updates](0016-immutable-generation-updates.md)
- [0017 · managed aws cli](0017-managed-aws-cli.md)
- [0018 · explicit av4 aws import](0018-explicit-av4-aws-import.md)
- [0019 · ssh agent signing](0019-ssh-agent-signing.md)
- [0040 · irnbru product identities](0040-irnbru-product-identities.md)
- [0051 · aws config credential import](0051-aws-config-credential-import.md)
- [0054 · consolidated script runner](0054-consolidated-script-runner.md)

## Package integration and prefix changes

The initial catalog, jq proof, prefix changes and preparation stages led to the shared store and versioned kegs.

- [0022 · irnbru package manager](0022-irnbru-package-manager.md)
- [0023 · irnbru publication boundary](0023-irnbru-publication-boundary.md)
- [0024 · reviewed jq bottle generation](0024-reviewed-jq-bottle-generation.md)
- [0025 · irnbru prefix and shared installation](0025-irnbru-prefix-and-shared-installation.md)
- [0026 · irnbru app and bru prefix](0026-irnbru-app-and-bru-prefix.md)
- [0027 · package cli and path setup](0027-package-cli-and-path-setup.md)
- [0028 · rust bru reconciliation and filesystem layout](0028-rust-bru-reconciliation-and-filesystem-layout.md)
- [0029 · full bottle preparation and generation sealing](0029-full-bottle-preparation-and-generation-sealing.md)
- [0030 · isolated bottle installation jobs](0030-isolated-bottle-installation-jobs.md)
- [0031 · supplied configuration and data](0031-supplied-configuration-and-data.md)
- [0032 · jq uses general bottle installation](0032-jq-uses-general-bottle-installation.md)
- [0044 · remove standalone bru](0044-remove-standalone-bru.md)
- [0045 · package installation from main app](0045-package-installation-from-main-app.md)

## Updates, recipes and CLI behavior

These increments introduced update discovery, dependency transitions, upgrade-all and the first package-specific recipes. Current publication and preparation rules are in the active index.

- [0035 · read only homebrew update checks](0035-read-only-homebrew-update-checks.md)
- [0036 · homebrew generation upgrades](0036-homebrew-generation-upgrades.md)
- [0038 · reviewed node preparation](0038-reviewed-node-preparation.md)
- [0039 · reviewed dependency transitions on install](0039-reviewed-dependency-transitions-on-install.md)
- [0041 · isolated declarative installation steps](0041-isolated-declarative-installation-steps.md)
- [0047 · cli upgrade all](0047-cli-upgrade-all.md)
