# AWS CLI

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | Amazon’s AWS CLI v2 behind an IrnBru-signed launcher. The installed CLI retains Amazon’s signature. |
| Upstream signature | IrnBru verifies the notarized Developer ID Installer package from AMZN Mobile LLC (team `94KV3E626L`) and the vendor signatures on its native payload. [Package verifier](../../Isotopes/aws/prepare.py) |
| Why this integration | AWS supports an external credential process. IrnBru can approve the calling command and supply credentials through that interface while using the original AWS executable. |

Install AWS CLI through IrnBru and run `command -v aws` to check that your
shell selects `/opt/bru/bin/aws`. This is IrnBru’s signed launcher for the
Amazon-signed CLI. Run `bru upgrade awscli` to install the version in the
[signed vendor catalog](../Packages/package-compatibility.md#vendor-releases).
The installer verifies the package and its contents against that catalog. Keep the IrnBru menu bar app running to handle credential requests.

When a new IrnBru build supplies a newer launcher, setup verifies the installed
Amazon files and uses them to prepare another revision without downloading the
CLI again. New commands use the new launcher immediately after activation.
Running commands keep their original launcher and vendor files. The Amazon
version shown by `aws --version` stays the same. Use `bru list` to see the
active directory and `bru cleanup awscli` to review inactive revisions.

After a successful install or update, the helper runs `aws --version` in the
background as your user. This gives macOS a chance to assess the CLI’s native
libraries before your first command. It requires no AWS credentials and does
not affect the installation result.

## Access keys and role profiles

Open the AWS Credentials table. Select a profile and import its access keys,
or enter a key pair manually under the desired profile name. The table reads
`~/.aws/config` and `~/.aws/credentials`. A complete pair in the credentials
file takes precedence. Import copies the pair into the helper’s protected
Keychain. Any plaintext copies in the original files still need separate care.

IrnBru generates a temporary AWS configuration for managed commands. It
cannot preserve custom destinations set with `endpoint_url` or `services`
in `~/.aws/config`. If either setting appears on the selected profile or
any of its role sources, IrnBru blocks import, manual key entry and managed
credential requests for that chain. This includes references to missing
services sections. Other profiles remain available. Use a separate profile
with AWS credentials intended for standard AWS endpoints. Keep custom
provider keys with their intended destination.

Select the profile explicitly or set `AWS_PROFILE` in your shell. For example,
with a protected profile named `work`, this prints the account and ARN in use:

```sh
aws sts get-caller-identity --profile work
```

To assume a role, add a profile like this to `~/.aws/config`, using your role ARN:

```ini
[profile deploy]
source_profile = work
role_arn = arn:aws:iam::123456789012:role/Deploy
region = us-east-1
```

Run the same command with `--profile deploy`. IrnBru resolves the source chain,
handles configured MFA and obtains temporary STS credentials. A missing source,
unknown profile, or circular chain stops issuance. Check spelling and custody
of the source profile if resolution fails. The table discovers the standard
files even when execution uses a custom AWS config path.

## IAM Identity Center

For a company portal, configure a modern `sso_session` profile. The first
approved command can start browser sign-in, or you can run
`aws sso login --profile work` explicitly. The helper stores the session in
its helper-owned Keychain and supplies temporary role credentials through
`credential_process`. Run `aws sso logout --profile work` to clear the local
session for every profile sharing it. See the [SSO setup, example profile,
supported partitions and refresh behavior](aws-sso.md).

## Console login

For an AWS console identity, choose a profile and region:

```sh
aws login --profile personal --region us-east-1
aws sts get-caller-identity --profile personal
aws logout --profile personal
```

Complete browser sign-in and paste the AWS verification code into IrnBru.
The helper keeps the refresh token and signing key in its Keychain and refreshes
temporary credentials after command approval. If AWS rejects the refresh token, IrnBru opens browser sign-in again.
Sign in as the same identity and paste the verification code to continue the
waiting command. Logout clears the local session. Credentials already issued by
either login method remain valid until they expire.

## What approval covers

Select a profile under **Credentials** to edit its **Execution Control** rules.
The helper uses the profile selected by the command. A role profile has its
own launcher rules even when it uses another profile’s access keys.
A timed approval window also binds the selected profile and resolved role
chain, including when two profiles share the same source access keys.
[Approval windows](../ADR/0057-two-minute-approval-windows.md)

Reads, writes and explicit disclosure (such as `aws configure export-credentials`)
have separate classifications. Commands that can require the original access
keys use **Elevated Secret Application**. Keep a separate access-key profile
for those operations. Signing in establishes an identity for later commands,
each of which still goes through the gate.

The vendor CLI receives a helper-generated configuration. External credential
processes, web identity and legacy inline SSO profiles are unsupported.
See the [named-profile design](../ADR/0052-aws-named-profiles.md) for import
precedence and the checks made before credential release.

## Credential access levels

| Level | Examples |
| --- | --- |
| Read Only | Listed service operations such as EC2 instance discovery. |
| Write Access | Reviewed operations such as stopping an instance, updating a stack, or deleting an S3 object. |
| Elevated Secret Application | Apply original keys where required, export credentials, obtain a role session, or read stored secret material. |

Unclassified requests use **Unknown** and require review unless denied. The helper checks the service, operation, and options. Overrides such as a custom endpoint or file-backed payload go to Unknown. If a command is denied, select the tool in IrnBru and expand the denied entry in **Authorization History** to see the reason and recovery steps. [Reviewed command forms](../../Sources/IrnBruAuthorization/AWSInvocation.swift)
