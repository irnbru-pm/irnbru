# Before you trust an intermediary

**Any code the launcher runs through this executable can use the launcher's permissions.** Clear **Always Trust** to approve only this request. IrnBru preselects it when macOS verifies that Apple signed the running intermediary, such as zsh, bash or sh. Saving trust from a request requires a separate confirmation. Newly enrolled Rex, Terminal, iTerm2, Ghostty and IrnBru-installed herdr launchers already allow Apple-signed zsh. You can revoke that permission in **Verified Launchers**.

Suppose ChatGPT runs Python to call gh. If you always allow that Python for ChatGPT, a Python project ChatGPT runs through the same executable can also call gh with ChatGPT’s access. The same applies to imported dependencies, startup files, tests and shell scripts. An agent can run code it did not write. A new project or chat does not isolate these permissions.

## What changes

- Checking **Always Trust** changes the approval button to name the intermediary. Confirming approves this request once and saves the intermediary for future requests from this verified launcher, including its endorsed helpers. The exception lasts across restarts until you revoke it. It applies across tools, accounts, projects and tasks. It does not grant permanent access to this credential.
- With **Remember matching approvals** enabled, the same running command can repeat an eligible, identical credential read for up to five minutes after you save trust. This approval does not open a timed window for other commands or cover saving or deleting credentials.
- The launcher’s gate rules, automatic signing assignments and matching timed approvals can now apply through that executable. They can permit access without asking again. A shell running Git could trigger signing for another repository. Review what the launcher can already do before accepting.
- A timed approval still requires the same running launcher, task context and other matching details. The interpreter may restart. Turning off **Remember matching approvals** or ending a window leaves permanent intermediary permissions in place.
- **Signed intermediaries** follow Verified Launcher identity checks. IrnBru verifies the running code, its signing requirement, applicable bundle identity and runtime protections on every use. Matching signed copies and updates can inherit the permission at other locations. Replacing the executable at the old path with a different signer does not transfer permission.
- **Root-protected intermediaries** use the exact resolved executable path under /opt/bru. IrnBru checks ownership and write protection throughout the path. A new versioned path needs its own permission. Root can replace the executable at the approved path. An ad hoc signature alone does not qualify.

## Why you might only see Allow Once

IrnBru permits **one live intermediary** when inheriting a verified launcher’s permissions. An approved Blessed Script can use its explicitly declared permissions through additional interpreters. The limit still applies to inherited permissions. An endorsed helper represents its launcher. Verified transport steps such as Git starting the signer or the managed AWS launcher starting the vendor CLI do not count toward the limit.

| Live chain | Approval behavior |
| --- | --- |
| ChatGPT → zsh → Git → bru-gpg | An approved zsh can use ChatGPT’s signing rules. |
| ChatGPT → zsh → Python → aws | Only Allow Once, even if both interpreters have permission. |
| ChatGPT → Python → zsh → Git → bru-gpg | Only Allow Once. Git is a verified step, but two interpreters remain. |

A separately enrolled Python can use its own rules when launched directly. It cannot remove the limit on nested interpreters. Denials still apply. **Allow Once** can cover matching reads within the same running command. A new invocation needs a fresh decision.

IrnBru checks live processes. If a shell replaces itself with the next executable, it no longer appears in the chain. This limit cannot tell you what code already ran.

## A narrower alternative for agents

Keep the exception off. Put instructions like these in AGENTS.md at the root of the project or in your agent’s global instructions.

> Invoke credentialed tools directly, one command per tool call. Avoid Python subprocess wrappers, shell scripts, pipelines and compound commands for these operations. If a wrapper is necessary, explain why and ask first.

Instructions can reduce prompts. They cannot enforce access control. A launcher may still start a shell, and project code can ignore instructions.

## Revoke access

Open **Verified Launchers**, find the launcher, choose **Revoke** beside the executable and save. Future requests through that intermediary lose the exception. Revocation cannot undo a signature or recover an issued credential. End active sessions or revoke credentials with the provider if exposure is possible.
