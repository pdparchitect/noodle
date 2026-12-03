---
guides: [user]
order: 0
---

# Using Pion

Pion puts a team of AI agents to work on your security: they monitor your
environment, investigate incidents and recommend responses, using the tools you
connect. Requests to contain an incident or issue temporary credentials wait
for your approval.

## Getting started

1. Open Pion and sign in to a harness on the welcome screen. Pion sets up a
   starter team of agents and the group they share.
2. Connect the services your team should use in **Settings → Tools**, and
   assign each to the agents that need it.
3. Choose **File → New Investigation** (⌘N), say what happened, and pick the
   team. Or just tell an agent what you have seen: when it finds something worth
   a record, it opens the Investigation itself and leads it.

## Temporary access for troubleshooting

When a connected tool cannot complete an investigation, an agent can request
temporary credentials if that provider and sign-in support them. The request
appears in the sidebar for your usual **Approve** or **Decline** decision. This
fallback is available across detection, audit and containment tools.

If approved, the agent receives a private file in its workspace, with its
location, expiry and instructions for using it without displaying the secrets.
It can use those credentials with suitable command-line tools or a script
where it has access to run them. Issuing credentials does not connect a computer
to a host or install the provider's tools for you.

The provider still decides what the signed-in account may issue and what those
credentials may do. The credentials expire at the reported time; removing the
tool assignment does not revoke credentials already issued by the provider.

Approval allows the agent to make direct provider calls for the approved
investigation. Those calls do not go through Pion's adapter checks or request
another approval from Pion. Their access can include resources and actions
outside the adapter's usual operations, wherever the provider permits them.

You can decline temporary access for any connected account and continue using
its ordinary tools. Extra token-creation permissions are optional where the
provider requires them. AWS Identity Center and renewable sign-ins use their
existing authentication instead; they have no separate Pion minting switch.
See the [setup guidance](setup-guide.md#optional-temporary-credentials) and the
service's own chapter for its permissions and limits.
