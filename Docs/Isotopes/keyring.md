# Keyring

Install **Keyring** from Packages or run `bru install keyring`. The installed tool appears under Hardened Tools. Add a service, account and value with **Add Secret**, or use the upstream CLI commands:

```sh
keyring set deploy production
keyring get deploy production
keyring del deploy production
```

`set` prompts for the value or reads it from stdin. `get` writes the approved value to stdout. Use `/opt/bru/bin/keyring` if another installation comes first on PATH. Service and account names are case-sensitive, up to 120 ASCII bytes each, start with a letter, digit or underscore, and may also contain periods, hyphens, plus signs and @. The sidebar shows the exact grant name alongside the entry’s actual Keychain attributes.

A retrieval is **Secret Disclosure**. The initial launcher policy requires approval. A reviewed script can declare one entry under `secrets`. Bless the script after editing its manifest. Use the normal CLI inside it:

```sh
#!/bin/sh
# --- irnbru
# secrets:
#   - keyring/deploy/production
# ---

DEPLOY_TOKEN=$(/opt/bru/bin/keyring get deploy production) || exit 1
```

A grant permits disclosure of that entry. Saving or deleting requires its own authorization. An explicit denial still applies. The helper retains the Keychain entitlement and applies the user’s iCloud sync and lock settings when creating an entry. The store is dedicated to user-supplied service/account pairs. Each cloud isotope continues to own its provider sessions.

The package supports the upstream get/set/del forms shown above. The fixed backend and isolated worker exclude alternate backend paths, plugin loading and interpreter overrides. Existing pre-Keyring named values remain accessible to their previously authorized `bru secret NAME` scripts. Installation performs no credential migration.

[Upstream](https://github.com/jaraco/keyring) · [IrnBru fork](https://github.com/irnbru-pm/keyring/tree/irnbru) · [Release pin](../../Isotopes/keyring/release.json) · [Helper protocol](secret-store-protocol.md)

## Credential access levels

| Level | Examples |
| --- | --- |
| Secret Disclosure | `get SERVICE ACCOUNT` returns that entry to stdout. |
| Separate approval | `set` and `del` change the stored entry. A grant to read an entry does not authorize either change. |

The helper verifies the service and account against the live command. [Keyring protocol](secret-store-protocol.md)
