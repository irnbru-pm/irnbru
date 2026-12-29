# IAM Identity Center profiles

**Migrate Credentials** lists named SSO sessions from `~/.aws/config`.
Select ⓘ to see which profiles share a session. After you
approve an import, IrnBru Helper looks up the matching session in
`~/.aws/sso/cache`. If the file is missing, migration continues and you can
sign in on first use. The helper checks the portal, region and
file format locally, then verifies the saved Keychain entry before offering to
remove the file. Removing it can sign other AWS tools out.

Expired sessions can be imported. On first use, IrnBru tries to refresh
the session when possible and prompts for sign-in if AWS needs you to
authenticate again.

You can leave a session unchecked. IrnBru keeps your profiles and asks
you to sign in when an approved command needs a session. No browser sign-in
is required during onboarding. AWS can still reject a revoked session on
first use.

Run `aws configure sso` to create a profile. Choose a named SSO session
and accept the default `sso:account:access` scope. The AWS wizard signs
you in to choose an account and role. It saves your profile in
`~/.aws/config` (or `AWS_CONFIG_FILE`) and uses a temporary login cache
that IrnBru removes when the wizard exits. Run `aws sso login --profile work`
with your chosen profile name to sign in through IrnBru separately.

You can also configure the profile by hand in `~/.aws/config`:

```ini
[profile work]
sso_session = company
sso_account_id = 123456789012
sso_role_name = Developer
region = us-east-1

[sso-session company]
sso_start_url = https://your-company.awsapps.com/start
sso_region = us-east-1
sso_registration_scopes = sso:account:access
```

Use your organization’s portal URL, Identity Center region, account ID, and
permission-set role name. The profile region controls ordinary AWS requests;
`sso_region` identifies the Identity Center instance.

```sh
aws sts get-caller-identity --profile work
```

Approve the command in IrnBru. If you need to sign in, the helper shows a code
and opens your browser. Confirm that the browser displays the same code, then
complete your organization’s sign-in. IrnBru uses AWS’s device authorization
flow; the AWS CLI does not perform the login.

You can also sign in explicitly:

```sh
aws sso login --profile work
```

IrnBru reuses a valid session and refreshes it when needed. Once AWS requires
interactive authentication again, IrnBru opens the browser after command
approval. SSO-backed `source_profile` / `role_arn` chains also work. IrnBru
never exchanges SSO role credentials with STS `GetSessionToken` or falls back
to stored long-lived keys.

## Sign out

```sh
aws sso logout --profile work
```

This removes the selected IrnBru session, including its refresh material.
Profiles with the same session name, portal URL, and SSO region share a session.
Logout invalidates IrnBru’s in-flight issuance and cached process credentials;
it cannot revoke credentials already delivered to AWS CLI. It does not sign
out your browser or alter the stock AWS CLI’s cache.

## Storage and supported configuration

Only the helper can read the SSO session from its protected Keychain access
group. Imported sessions follow your Keychain settings and include refresh
information when available. Normal managed commands use Keychain independently
of the original AWS CLI cache.
Every credential request still passes through the AWS gate. A session login
does not authorize later commands on its own.

The Credentials table lists SSO profiles without offering access-key import.
Custom `AWS_CONFIG_FILE` paths work at execution; the table reads the standard
`~/.aws/config` path.

This implementation supports modern `sso_session` profiles in the commercial
and GovCloud partitions, with `sso:account:access` scope. Legacy inline SSO,
China/isolated partitions, bearer-only profiles, and additional scopes are unsupported.
For console identities, see the [managed AWS login instructions](aws.md#console-login). Managed
`sso login/logout` accepts `--profile`; vendor login flags do not apply.

Reference: [AWS IAM Identity Center configuration](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html).

SSO profiles use the same [AWS credential access levels](aws.md#credential-access-levels).
