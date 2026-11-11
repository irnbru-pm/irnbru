# IrnBru

IrnBru is a new kind of package manager for a new kind of developer.
It installs Homebrew packages but immutably—you still don’t need `sudo` but you
do have to approve installs with your fingerprint.
Packages that count get execution control so agents and malware can’t just do
whatever they want without a human in the loop.
Crucial packages are patched so they stop storing plaintext secrets.

Update, install, approve execution and control secrets for packages across all
your Macs or even from your iPhone.

> From the creator of Homebrew.


---

Requires Apple Silicon and macOS 27+. Currently focused on one Mac; remote
approvals are planned. Touch ID is configurable, and execution/secret controls
apply only to integrated tools—not every installed package.

## Get started

[Build and install IrnBru](docs/development.md#irnbru-installation), then
[set up the CLI](docs/development.md#command-line-installation).

```sh
bru install jq gh
bru upgrade jq
bru list
```

## Documentation

- [Package compatibility and troubleshooting](docs/package-compatibility.md)
- [Filesystem layout](docs/adr/0033-unified-package-store.md) · [Configuration examples](docs/adr/0034-keg-local-supplied-examples.md)
- [Blessed scripts](docs/blessed-scripts.md)
- [Isotopes](Isotopes/README.md) · [Release maintenance](docs/isotope-builder.md)
- [Development](docs/development.md) · [Current plan](docs/irnbru-integration-plan.md) · [Architecture decisions](docs/adr/)

Shared security model: [domain language][domain], [architecture][architecture]
and [positioning][positioning].

[domain]: https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md
[architecture]: https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md
[positioning]: https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md
