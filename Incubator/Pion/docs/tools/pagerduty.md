---
guides: [setup]
---

# PagerDuty

The **PagerDuty** tool reads a PagerDuty account's incidents, with how quickly
each was acknowledged and resolved and by whom, one incident's whole timeline
and notes, its services and their escalation policies, who is on call, and its
users and their roles. Agents use it to gather evidence for an audit, such as
SOC 2's incident response and monitoring controls or ISO 27001's incident
management: the population of incidents in a period, how a sampled incident
was handled, that every service escalates to someone who is on call, and who
administers the account. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How PagerDuty limits what Pion can do

Pion reads through PagerDuty's **REST API** with a **general access REST API
key** created with **Read-only API Key** checked. A read-only key can only
read: PagerDuty refuses everything else it is used for. It keeps the key in
this Mac's Keychain and sends it as `Authorization: Token token=…`, only to
your account's service region: `api.pagerduty.com` in the United States, or
`api.eu.pagerduty.com` in the European Union.

| What | What to give |
| --- | --- |
| **Key** | A general access REST API key with **Read-only API Key** checked, described as Pion. It reads the whole account, which the tool needs to see every incident, service, escalation policy, on-call and user. |
| **Who creates it** | An **Admin**, a **Global Admin** or the **Account Owner**: only they may create general access keys. |

A user's own API token can also be used, but it cannot be made read-only: it
may change whatever its user may, and reads only what that user may see.
check-access says which kind of key it was given, and for a user's token, the
user's role.

**Revoking.** In **Integrations › Developer Tools › API Access Keys**, choose
**Disable** next to the key to stop it at once, which can be undone, or
**Remove** to delete it for good.

**Limits.** PagerDuty limits how many requests a key may send each minute.
`response-times` sends one request for each incident it reads, up to 100, so
read large periods in parts.

## Setting it up

1. **Open API Access Keys.** In PagerDuty, signed in as an Admin, a Global
   Admin or the Account Owner, open **Integrations › Developer Tools › API
   Access Keys**: `/api_keys` after your account's address, such as
   `https://kestrel.pagerduty.com/api_keys`, or
   `https://kestrel.eu.pagerduty.com/api_keys` in the EU region. Choose
   **Create New API Key**.
2. **Create the key.** Describe it as Pion, check **Read-only API Key**, and
   choose **Create Key**. PagerDuty shows the key only once.
3. **Add the tool** with the key, and choose the
   service region your account is in: the European Union when its address
   ends in `.eu.pagerduty.com`.

Then ask an agent to run **check-access**.

## What agents can do

- `incidents` lists the incidents created in a period of up to 180 days, 90
  when not given, by urgency, status or service: each one's urgency, status,
  priority, service and escalation policy, when it was created and resolved
  and by whom, and the median time to resolve.
- `response-times` reads, for up to 100 of those incidents, when each was
  first acknowledged and by whom, and when and by whom it was resolved, with
  the medians. It flags incidents resolved without anyone acknowledging them,
  and which of these their service or a timeout resolved rather than a
  person.
- `incident-timeline` reads one incident, by its ID or number, in full: every
  entry of its timeline, such as who was notified, who acknowledged,
  escalated, reassigned and resolved it and when, and its notes.
- `services` lists the services with their status, teams and escalation
  policy, and each policy's levels, targets and delays. It flags escalation
  policies with only one level and disabled services.
- `on-call` says who is on call, now or at a given time, for each escalation
  policy and level, from which schedule and until when, and flags escalation
  policies with nobody on call at the first level.
- `users` lists the users with their base role, email, job title and teams,
  counts them by role, names the Account Owner and Global Admins, and lists
  invitations not yet accepted.
- `check-access` tries each read once; see below.

All times are in UTC.

## When something does not work

Ask an agent to run **check-access**. It reads one incident from the last 30
days and its timeline, and one each of the services, escalation policies,
on-calls and users, and says what works and, for what does not, what to
change. It then says whether the key is the account's general access key or a
user's token.

- **"did not accept the key"**: the key is wrong, disabled or removed, or
  belongs to an account in the other service region.
- **"may not read this"**: a user's token reads only what its user may. Use a
  read-only general access key.
- **"rate limiting"**: wait a minute before trying again.

## What to check on a live account

These follow PagerDuty's documentation, but were tested only against
stand-ins:

- PagerDuty does not say through its API whether a general access key is
  read-only: check **Access Level** for the key in **API Access Keys**;
- that an incident's overview, which `response-times` reads, always holds
  its acknowledgements and resolution;
- that on-call at a single moment lists every escalation policy level filled
  at that moment.
