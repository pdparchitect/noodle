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
2. Connect the services your team should use in **Settings → Tools**.
   Click **Assignments** beside a tool and switch it on for each agent that
   needs it. Search by name or description. Each change saves immediately.
3. Choose **File → New Investigation** (⌘N), say what happened, and pick the
   team. Or just tell an agent what you have seen: when it finds something worth
   a record, it opens the Investigation itself and leads it.

## Never miss an Investigation

Pion notifies you when an agent opens an Investigation, even while you are using
Pion and whatever a group’s notifications are set to. To make sure it reaches you:

1. In **System Settings → Notifications → Pion**, allow notifications and choose
   **Persistent** so each one stays until you dismiss it.
2. In **System Settings → Focus**, choose each Focus you use, Do Not Disturb
   included, and add Pion to the apps allowed to notify you.

## Keep Pion running

Agents and alerts stop while Pion is closed. In **Settings → General**, turn on
**Keep Pion running**. Pion then opens when you log in, and opens again if it
crashes or is force quit.

If you quit Pion, it stays closed. A notification reminds you after five minutes
and then every hour, until you open it.

If the switch says it needs approval, choose **Open System Settings** and turn
Pion on in **Login Items**.

Nothing runs while your Mac is asleep, off or offline, and no notification can
tell you so.

## Pion in the menu bar

In **Settings → General**, turn on **Show Pion in the menu bar** to keep an eye
on things with the window minimised or closed. The icon is red when your most
severe open Investigation is critical, orange when it is high, and black or
white otherwise. It pulses while agents work on an Investigation.

Click it for your most recent open Investigations, each with its severity. The
ones being worked on pulse too. Your computers are below them, with their status.
Choose any of them to open it.

An agent in several Investigations counts as working on the one with the newest
message. With **Reduce Motion** on in macOS, a dot shows instead of the pulse.

## Dashboards and presentations

Ask an agent to make an applet from the findings in an Investigation. For example,
“Make a timeline of this incident for the morning briefing. Leave out personal details.”
Click the preview to open it. The **Shared** stack in the conversation toolbar lists
what the team has shared there. The **Applets** section of the sidebar shows applets
across conversations.

Applets run offline. Ask the agent for an update when the underlying figures change.
Opening a shared link from another app on this Mac brings the current version up
in Pion. Ask for a separate copy if you want to keep the original briefing.

Open **Settings → Storage** to manage computer storage or see the data saved by
each applet. To clear an applet’s saved data, close it, select **Applets** and click
**Remove** beside its name. The applet stays available.

## Threat model

**Window → Threats** shows how an entry point could reach a target. Each row
counts one pair of entry and target access levels, even when several routes
connect them. Select a row to see the route, its evidence and the
Investigations behind it. Agents match assets
across Investigations by name and kind or by a shared identifier, such as an
account ID or hostname. Services can share an IP address behind a load
balancer or CDN. Pion displays the address on each asset and keeps the
services separate unless they also match by name and kind or another identifier.

You can ask any agent to check the combined Assets and Threats views, even
from the Team chat. For example, ask “Which records did Pion group under
this hostname?” or “Which open threats involve this service?”

All agents can see asset names, identifiers, Investigation references, routes
and ratings across open and closed Investigations. These summaries are
read-only. An agent needs to belong to an Investigation to read its messages,
findings and supporting evidence or to change its case record.

Hover over the bars in Threats to see **risk**. Open threats show one neutral
bar for Low, two for Medium, three orange bars for High and four red bars
for Critical. In Assets and Investigations, the bars show **severity**.

The target shows **impact**, the harm that someone
could cause with the access shown. A route through a service can continue
only when the access granted matches the next step’s requirement exactly.
For example, ordinary use of a service cannot satisfy a step that requires
administration. Pion distinguishes connecting, ordinary use, reading,
writing, running code and administration.

Tell the team which data and operations each kind of access affects.
Keep a sanitised export separate from the live database when the consequences
differ. Team members can propose impact ratings. The latest lead decision
for each kind of access applies across Investigations.

**Likelihood** depends on what someone needs to get started and how feasible
each step is. Open access starts at Very likely, credentials at Likely,
credentials with a second factor at Possible and an existing foothold at
Unlikely. The least likely step can lower that starting level. Pion shows
the most likely open route, preferring stronger evidence and then fewer steps
when likelihood is equal. A better supported alternative appears in the details.

| Likelihood | Low impact | Medium impact | High impact | Critical impact |
| --- | --- | --- | --- | --- |
| Very likely | Medium | High | Critical | Critical |
| Likely | Medium | Medium | High | Critical |
| Possible | Low | Medium | High | High |
| Unlikely | Low | Low | Medium | Medium |

**Confidence** tells you how well the evidence supports the route. A solid
line means direct evidence verifies the step. A dashed line means agents
inferred it from indirect evidence. A dotted line means an assumption remains.
The least certain step sets the confidence for the route. **Needs Verification**
counts open threats with an inferred or assumed step or an incomplete review.
Older routes with missing ratings or access details show **Needs review**.
Missing likelihood defaults to Possible. Older steps without access details
can connect only to other steps and marks without those details. During
review a route can disappear while the team updates the remaining steps.
Only a recorded control can show a route as blocked.

Click **Access needs review** to ask the team about missing details. The
message includes the record IDs for the selected Investigation. You can edit
or replace it before clicking **Send**. If more than one Investigation needs
review, switch between them to edit separate drafts. **Send** posts only to
the selected Investigation. **Cancel** closes the window without sending.

**Block First** estimates which single link would reduce risk most. Pion
checks other routes and shows how many affected threats would close and how
many would stay open. Each open threat contributes one point for Low risk,
two for Medium, three for High or four for Critical. A mitigated threat
contributes zero. The estimate includes any drop in risk on remaining routes.

Click the link under **Block First** to see all affected threats, including
those hidden by your filters. Pion highlights the link in the graph and
scrolls to its evidence. Click an Investigation reference to open it.
Choose **Back** to return to your previous search, filters and selection.

Use the toolbar to filter threats by status and minimum impact. Search for an
asset anywhere along the displayed path, or enter an Investigation title or
reference. The list shows matching threats. The totals above it still cover
all threats.

A threat stays **Open** while any recorded route remains open. Agents ask
you to approve a **control** when they find evidence that a step is blocked.
An approved control applies across Investigations. Once every route is
blocked, the threat is **Mitigated**. To check whether a control still holds,
ask the team to review it. Only direct evidence collected after the control
and recorded as verified can lift the block.

## Keeping Assets and Threats to what matters

Agents record every host, account and service a case involves, and many matter
only there. **Window → Assets** starts with **Key Assets**: those recorded in
more than one Investigation, linked to another asset, or marked as an entry
point or target. Choose **All Assets** in the toolbar to see the rest. A search
looks through all of them.

To leave a whole Investigation out, such as a fleet review, Control-click it in
the sidebar, choose **Include In** and turn off **Assets**, **Threats** or both.
Its case keeps everything, including its own threats. An asset another
Investigation also recorded stays, without this case's findings.

Leaving a case out of Threats can hide an open threat, so only you can do it,
and both windows say how many Investigations are left out. Agents see which ones
when they check Assets or Threats.

## Reading everything

A tool stops after a set amount, such as the newest 100 events, so an ordinary
question is answered quickly and spends few of the requests your service
allows. The result says when there was more.

When an answer needs all of it, such as a count over the whole company, agents
can ask for everything, and the scripts they write get it unless they ask for
less. You can also tell an agent to read everything. A full read takes longer,
up to an hour for a large account, and spends more of the service's request
allowance, which your other integrations may share. Some services end a search
at a limit of their own, such as 50,000 results in Splunk; the result says when
that happened.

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
