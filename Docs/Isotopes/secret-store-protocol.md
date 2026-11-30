# Secret store protocol v1

Keyring is the reference client for a user-selected secrets manager. A partner can reuse its wire format and register a separately reviewed isotope. Registration binds the package pin, code-signing identity, helper endpoint, credential namespace and grant prefix. The current helper admits the Keyring identity on its Keyring endpoint. Support for a new manager requires an IrnBru integration and an independently signed package.

## Transport and identity

The signed launcher starts its sealed worker with a private Unix stream socket on file descriptor 3. The worker clears descriptor inheritance. Each message is a four-byte unsigned big-endian length followed by that many bytes of UTF-8 JSON, with a maximum of 262144 bytes. Read until the entire frame arrives. The launcher forwards the payload as XPC data under `request` to the helper’s registered Mach service. For Keyring this is `dev.mxcl.irnbru.keyring-approval`. It authenticates the helper and returns its `response` data as one socket frame. A `review` event indicates that a human decision is pending. Disconnects, invalid frames and refusals terminate the operation.

The helper authenticates the launcher and live process, checks its installed executable and active code hash, and validates the operation against its actual command arguments. An entry is always relative to the registered manager. The client supplies no Keychain service identifier, access group, launcher identity, access level or claim of script approval.

## Requests and replies

| CLI action | Request | Success value |
| --- | --- | --- |
| Read one entry | `{"version":1,"op":"use","service":"deploy","account":"production"}` | The entry string, or null for an absent record |
| Create or replace | `{"version":1,"op":"save","service":"deploy","account":"production","value":"synthetic example"}` | null |
| Delete | `{"version":1,"op":"delete","service":"deploy","account":"production"}` | null |

A successful reply is `{"ok":true,"value":...}`. Failure is `{"ok":false,"error":"reason"}`. Only save accepts a non-null value. Values are nonempty UTF-8 strings of up to 64 KiB without NUL. The [Keyring page](keyring.md) defines its service and account syntax. Version 1 has no store-wide read or enumeration operation on this channel.

## Authorization

The helper constructs the exact grant from the registered manager, service and account. For Keyring it compares the live launcher arguments with `get SERVICE ACCOUNT`, `set SERVICE ACCOUNT`, or `del SERVICE ACCOUNT`. Reads classify as Secret Disclosure. An entry grant can authorize only a read with that exact script scope. Ordinary invocations use the launcher gate. Edits use the credential mutation approval path. Pending operations capture the original record and recheck it, caller identity, cancellation, installation and policy before fulfillment. A stale request fails and the caller can retry.

To integrate another store, provide a pinned fork, a fixed worker backend, a mapping from verified command to operation and entry, and a helper-owned namespace. Test a different account, an undeclared read, a denied write, caller disconnect, and a record changed during review. Exercise the same approved and denied operations through the upstream CLI. Keep secret bytes out of arguments, errors and logs. [Reference worker](https://github.com/irnbru-pm/keyring/blob/irnbru/isotope/bootstrap.py) · [Helper implementation](../../Sources/IrnBruHelper/OAuthService.swift)
