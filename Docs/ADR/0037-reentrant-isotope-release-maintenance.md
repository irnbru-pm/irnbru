# 0037. Distribute Isotopes independently of the app

Keep credential integrations close to upstream. Prefer an existing credential-provider hook where it can enforce the gate. When the CLI needs a patch, preserve its dispatcher and change the credential path. Each integration needs its own decision about what the worker can see and which credential operations the helper can authenticate.

The app carries reviewed minimum versions and fallback downloads. For independently updated Isotopes, the helper checks the configured repository’s latest stable release. A compatible higher upstream version or IrnBru revision can ship independently. GitHub supplies release metadata, including the digest. The helper binds approval to the selected asset and checks its size and digest even on cache hits.

The installer independently checks the release fields, size, digest and signing identity, plus the signed version and code hash where available. It rejects stale replacements and downgrades and records the release in the protected generation receipt. The helper rechecks the active generation before releasing credentials.

Google Cloud’s release combines the pinned SDK, Python runtime and credential adapter before signing. At installation IrnBru assembles Amazon’s pinned distribution with the app’s signed launcher stub and reviewed file manifest. During CLI setup, the installer refreshes the launcher only when the bundled `IrnBruAWS` component version exceeds the installed version. An unversioned launcher counts as version zero. If AWS is running, the refresh waits until a later setup. The installer verifies the bundled launcher and atomically swaps the generation’s `bin` directory with one containing the new launcher and its receipt. The vendor tree and public command link stay in place. The app build ships no complete Isotope payloads.

Fork maintenance uses independent checkouts. The release builder hands off upstream changes for review, resumes at the reviewed commit, signs and verifies artifacts, and checks uploaded bytes. Retries preserve published tags and assets. Keep the release pins under one directory per command so reviewing an app update does not require a source submodule.

[Reviewed distributions](../../Isotopes/README.md) · [Downloader](../../Sources/IrnBruHelper/ToolDownload.swift) · [Maintainer workflow](../Isotopes/isotope-builder.md)
