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

## Threat model

As agents investigate, they record not only the hosts, identities and services
involved but how one reaches another: a staff account that signs in to Google
Workspace, a GitHub repository that deploys to a cluster, a cluster that holds a
database password. Each of these links shows in the Investigation's case record,
with the evidence that it works, or as assumed until there is some.

Agents also record what identifies an asset exactly, such as an account ID, an
email address, a hostname or a repository. Entities that share an identifier
are one asset in Assets and Threats, whatever each Investigation called them.
IP addresses are kept for reference only. Services sharing an address stay separate.

Agents also mark which assets are **entry points**, where an attacker could
start, such as a staff account, a laptop or a pull request anyone can open,
with how exposed each is: open to anyone, needing credentials, needing
credentials and MFA, or needing a foothold inside first; and
which are **targets**, what an attacker would be after, with the impact of
losing each. They mark them as they find them, and you can ask them to: tell
the team which assets matter most, or that one is no longer exposed. The newest
mark of an asset in any Investigation decides, so a later Investigation can
change what an earlier one said.

**Window → Threats** then lists every entry point that can reach a target
through the recorded links, the most exposed and most damaging first, with a graph of the assets on the
way and, for the threat you select, each step with its evidence and the
Investigations that recorded it. **Block First** names the link on the most
open threats.

Click the link under **Block First** to see all affected threats, including
those hidden by your filters. Pion highlights the link in the graph and
scrolls to its evidence. Click an Investigation reference to open it.
Choose **Back** to return to your previous search, filters and selection.

Use the toolbar to filter threats by status and minimum impact. Search for an
asset anywhere along the displayed path, or enter an Investigation title or
reference. The list shows matching threats. The totals above it still cover
all threats.

A threat is **Open** while any way to the target is open, and **Assumed** when
that way includes a link nobody has shown works yet. An agent records a
**control** when it finds what stops a link, such as security keys enforced or
reviews required, with the evidence that it is in place. A control waits for
your approval like any other change. Once every way is blocked, the threat is
**Mitigated**.

Links between the same two assets join up across Investigations, so an
Investigation can block a link that another one found. To check that a control
still holds, open a new Investigation and ask for it. If that Investigation
finds evidence that the link works again, the block is lifted and the threat
reopens. An agent only saying the link exists does not lift it.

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
