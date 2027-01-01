# Trust the agent to endorse an operation

Proposal for discussion. No change to shipped behavior.

Suppose I ask my agent to run a downloaded app to summarize the open PRs
in `acme/widget`. I trust the agent to decide what belongs to that task.
I haven't given the app, its plugins or the shell permission to use my
GitHub account.

Today I can [trust an intermediary](../Integrations/intermediaries.md)
across tasks or approve individual requests myself. In the proposed model
IrnBru asks the agent that started the app. **Launching the app gives it
someone to ask. It grants no access.**

## What the agent sees

While the app runs, IrnBru might ask the agent this question:

> The app you launched wants to list open pull requests in acme/widget
> on github.com using your work account. The app will receive the results.
> Endorse once, decline, or ask the user?

The agent can endorse that read and decline a second read of
`acme/payroll`, even if both came through the same Python interpreter.
If the app asks to print a token and the user has forbidden disclosure,
IrnBru denies it without consulting the agent.

The example assumes IrnBru can enforce the stated scope. Today's
[gh patch](../Isotopes/gh.md) distinguishes token use from disclosure.
A token lookup alone cannot promise which repository the CLI will read.

## Who decides

The user chooses which agents may endorse which operations. In this mode,
an agent's existing automatic permissions set the upper bound for what it
can endorse. A user-only prompt still goes to the user. Denials still win.
An agent can always decline or refer a decision to the user.

For a delegated run, check for endorsement before any inherited allow,
remembered approval or timed window can satisfy the request. Never save
an endorsement as launcher or intermediary trust. Keep ordinary interactive
launches separate. A request with no proven origin gets no agent authority,
even if a trusted shell appears in its ancestry.

## How to get back to the right agent

1. A verified agent host opens a private channel to IrnBru for one task.
   The host binds it to the conversation that requested the launch. Two
   chats in the same app must be able to give different answers.
2. The host registers the launch with IrnBru before the app runs. The
   helper records the live execution and its task. For a first experiment
   support only a direct child with a verifiable live chain to the tool.
   Treat intermediary identities as evidence for the agent to inspect.
   No number of interpreters establishes permission.
3. The helper verifies the tool and constructs a structured request from
   the operation it can enforce. Send it over the original channel. Keep
   app-supplied text out of the instructions and omit secrets. The host
   must service requests while the launch call is blocked. A chat that
   can only respond after the command exits will deadlock.
4. Bind the reply to a single pending request, run, execution, account
   and operation. Recheck the caller, policy and operation before use.
   Discard late or duplicate replies. Cancellation, lost provenance or
   disconnect ends the delegated path. Never retry as a trusted launcher.
5. Record which task endorsed what in Gate History so the user can review
   the decision and revoke future delegation.

A task ID in the environment can help display context. It cannot authenticate
a reply. The downloaded app must never inherit the host's answering channel.

## Where deeper hooks pay off

- **Agent host.** Add a launch hook and an independent callback into the
  originating task. This is the first dependency to test with a real host.
- **Patched tool.** For the PR example, mediate the authenticated request
  after resolving the host, account, repository and query. Bind approval
  to what gets sent. A changed target or broader query needs a new decision.
  If all we can enforce is credential use, show that broader scope or
  require human review.
- **App launch.** A GUI launch may hand work to an already running app.
  Two agents could then share one process. A process tree cannot tell
  which task caused the next request. Require a verifiable per-operation
  handoff or leave that case outside delegation.

This covers operations IrnBru mediates. Running an ordinary installed
binary, reading local files or using an exported token may never contact
the helper. Covering those actions would require separate controls.

## First experiment

Use two concurrent tasks in one host, a fixture app and a simulated
GitHub operation with no real credentials. Have the app call through
a shell and Python. Verify that each task answers while waiting, that
only the intended task can release its own read, and that a second read
asks again. Then swap replies, change the repository, disconnect the
agent and revoke permission mid-request. None should release the read.

The product decision after that experiment is whether a direct tool call
from the authenticated host counts as its own endorsement. If so, the host
must explicitly identify that one call. A descendant cannot claim the same
privilege merely by looking like a direct invocation.
