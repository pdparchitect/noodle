---
guides: [setup]
---

# Opsgenie

The **Opsgenie** tool reads an Opsgenie account's incident response and
on-call records as audit evidence: the alerts and incidents raised in a
period, who acknowledged and closed each alert and how soon, one alert's full
log, the on-call schedules and escalation policies, and the users and teams
with their roles. Auditors sample these for SOC 2 and ISO 27001 controls on
monitoring, incident response and access. It only reads.

**Opsgenie is ending.** Atlassian stopped selling Opsgenie in June 2025 and
ends it on **15 December 2027**. Then the account is shut off, data not
moved is deleted, and the API's configuration reads (users, teams, schedules
and escalation policies) are retired; Atlassian promises only the alert and
integration endpoints beyond it. Atlassian's
successor is **Jira Service Management**, which Pion reads with its Jira tool.
Plan the move, and collect any Opsgenie evidence you still need, before then.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Opsgenie limits what Pion can do

Pion reaches Opsgenie's API for the account's region, `api.opsgenie.com` or
`api.eu.opsgenie.com`, with an **API key** from **API key management**. It
keeps the key in this Mac's Keychain and sends it as
`Authorization: GenieKey …`, only to that address. To revoke it, delete the
key in **Settings › App settings › API key management**.

An API key from API key management reaches the whole account, limited only by
the rights ticked when it was made. Give Pion a key of its own with the least
rights that read what it reads:

| Right | Give it? | Why |
| --- | --- | --- |
| **Read** | Yes | Reads alerts, their logs and incidents. |
| **Configuration Access** | Yes | Lets the key reach users, teams, schedules and escalation policies. With **Read** alone it reaches only alerts and incidents. |
| **Create/Update** | No | Would let the key change Opsgenie, which Pion never does. |
| **Delete** | No | Would let the key delete alerts, incidents and configuration. |

Opsgenie does not tell Pion which rights a key holds, so check-access cannot
warn about a key with more: check them yourself in API key management.

Only the account owner and admins can open API key management. A key stays
working when the person who made it leaves; delete it when Pion no longer needs
it.

**Limits.** Opsgenie limits how many API requests an account may send each
minute, and refuses the rest for a while. A page of alerts sends two requests;
`on-call` sends three; `teams` sends one, then one for each team it lists.

## Setting it up

1. **Open API key management.** Signed in to Opsgenie as the account owner or
   an admin, open **Settings › App settings › API key
   management**:
   `https://<your-account>.app.opsgenie.com/settings/api-key-management`, with
   your account's own address. Choose **Add new API key** and name it Pion.
2. **Give it only Read and Configuration Access.** Leave **Create/Update**
   and **Delete** unticked. Save it and copy the key.
3. **Add the tool.** Choose the region: **European Union** if you open
   Opsgenie at an address ending `app.eu.opsgenie.com`, otherwise **United
   States**. Enter the key.

Then ask an agent to run **check-access**.

## What agents can do

- `alerts` lists the alerts created in a period, 30 days when none is given,
  oldest first, up to 100 at a time: priority, status, owner and source, who
  acknowledged and closed each and how long after it was created. It gives how
  many Opsgenie counted in the period, how many of each priority were shown,
  and names the alerts never acknowledged.
- `alert-log` reads one alert, by its number or ID, and its log, oldest first:
  every notification, acknowledgement, escalation, note and close, by whom and
  when, 100 entries at a time.
- `incidents` lists the incidents created in a period, 90 days when none is
  given, optionally of one priority or more urgent, with status, owner team
  and how many responders of each kind, and when each was created and last
  updated.
- `on-call` lists every on-call schedule with its owner team, its rotations and
  how many people are in each, and who is on call now, and every escalation
  policy with its rules. It names schedules nobody is on call for and rotations
  with no one in them.
- `users` lists users with their role, when each was added, and whether they
  are blocked or have not verified their account, and names the owners and
  admins.
- `teams` lists teams with their members and each member's team role, and
  names the teams with no team admin.
- `check-access` tries each read once; see below.

Periods are whole days in UTC, up to a year.

## When something does not work

Ask an agent to run **check-access**. It reads one alert, one recent incident,
one user, and the teams, schedules and escalation policies, and says for each
whether that works and, if not, what to change. It then names the account and
its plan.

- **"did not accept the key"**: the key is wrong or was deleted, or the
  account is in the other region. Check the region, or make a new key.
- **"may not read alerts"**: the key lacks **Read**. Make a new key with
  **Read** and **Configuration Access**.
- **"may not read Opsgenie's configuration"**: the key lacks **Configuration
  Access**, so users, teams, schedules and escalation policies are refused.
- **"does not include incidents"**: the account's plan has no incidents, so
  there are none to read.
- **"rate limiting"**: wait before trying again.

## Caveats

- Opsgenie gives an alert's acknowledgement and close times as how long after
  it was created they came, and who did each; an alert acknowledged or closed
  by a rule or an integration names that instead of a person.
- Opsgenie names the people in rotations and escalation rules by ID only;
  `on-call` names who is on call now by username.
- Opsgenie's API gives no last sign-in for users, so `users` cannot show who
  has stopped using it.
- After 15 December 2027 the configuration reads (users, teams, schedules and
  escalation policies) are retired; Atlassian promises only the alert and
  integration endpoints beyond it, and nothing once the account is shut off.

## What to check on a live account

These follow Opsgenie's published API description and documentation, but
were tested only against stand-ins:

- that the address of API key management above opens it for your account;
- that a key with only **Read** and **Configuration Access** reads users,
  teams, schedules and escalation policies, and is refused every change;
- that a plan without incidents refuses them as described.
