---
guides: [setup]
---

# Datadog Audit

The **Datadog Audit** tool reads Datadog as audit evidence: the monitors that
alert on your systems and whom each one notifies, the Audit Trail of who
changed what in Datadog, how long logs are kept, and the incidents declared in
a period with their milestones. Agents use it for questions such as "are the
production services monitored, and does someone get paged?", "are logs kept
as long as the policy says?" and "were incidents handled and resolved?", the
evidence SOC 2 (CC7.2, CC7.4, A1) and ISO 27001 (A.5.24 to A.5.27, A.8.15,
A.8.16) auditors ask for. It only reads.

It sits beside the **Datadog** MCP server in the catalogue, which signs in
through the browser and serves Datadog's own tools for querying logs, metrics
and traces in an investigation.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Datadog limits what Pion can do

Pion reads Datadog with a **Service Access Token**: a token that belongs to a
Datadog service account, not to a person, and needs no API key beside it. It
keeps the token in this Mac's Keychain and sends it as
`Authorization: Bearer …`, only to the API of the site you choose, such as
`api.datadoghq.eu`. Tokens start `ddsat_`.

Two things limit what Pion reads, and both must allow a read:

- **The token's scopes** say what it may do at all. Datadog requires at least
  one, and the token can do nothing outside them.
- **The service account's roles** say what the account itself may do. A scope
  the roles do not grant gives nothing.

Give Pion a service account of its own, so its access can be set and revoked
alone, and so Datadog's Audit Trail records its reads under its own name:

| What | What to give |
| --- | --- |
| **Role** | A custom role, such as **Pion Evidence**, with only these permissions. |
| `monitors_read` | Monitors: the alert rules, their state and whom they notify. |
| `audit_logs_read` | Audit Trail events. This permission is otherwise only in the **Datadog Admin Role**, which is why a custom role is needed. |
| `logs_read_config` | Log indexes: their retention, filters and exclusion filters. |
| `logs_read_archives` | Log archives: where logs are kept beyond an index's retention. |
| `incident_read` | Incidents and their milestones. |
| **Service account** | One for Pion, with only that role. |
| **Token scopes** | The same five. No write scope. |

Don't give the service account the **Datadog Admin Role** or **Datadog
Standard Role**: they change Datadog, which these tools never do.
check-access says when the account's roles allow changes.

**The token can expire.** Datadog lets a Service Access Token last a day, a
month, a year, a custom time or never. When it expires, every read is
refused: create a new one and enter it again. A token you never let expire
should be revoked when Pion no longer needs it.

**Datadog shows a token once.** Copy it when you create it.

**Application keys are not supported.** Datadog's older pair of an API key
and an application key goes in two headers; Pion sends one. Use a Service
Access Token instead, as Datadog itself now recommends for integrations.

## Setting it up

1. **Make the role.** In Datadog, open **Organization Settings › Roles**, at
   [app.datadoghq.com/access/roles](https://app.datadoghq.com/access/roles) on
   US1, or `/access/roles` after your site's address on another site, such as
   `https://app.datadoghq.eu/access/roles`. Choose **New Role**, name it Pion
   Evidence, and give it the five permissions above. If there is no **New
   Role**, turn on custom roles from the gear at the top of the page first.
   Creating roles takes the **User Access Manage** permission.
2. **Make the service account.** Open **Organization Settings › Service
   Accounts**, at
   [app.datadoghq.com/organization-settings/service-accounts](https://app.datadoghq.com/organization-settings/service-accounts)
   or `/organization-settings/service-accounts` after your site's address.
   Choose **New Service Account**, enter the name Pion and an email address,
   such as a team mailbox, and assign it only the Pion Evidence role.
3. **Create the token.** Open that service account, and under **Access
   Tokens** choose **New Token**. Name it Pion, choose an expiration, and
   under **Select Scopes** choose the same five. Copy the token.
4. **Add the tool** with the token, and choose the **site** in the address
   you open Datadog at: US1 for `app.datadoghq.com`, US3 for
   `us3.datadoghq.com`, US5 for `us5.datadoghq.com`, EU1 for
   `app.datadoghq.eu`, AP1 for `ap1.datadoghq.com`, AP2 for
   `ap2.datadoghq.com`, UK1 for `uk1.datadoghq.com`, US1-FED for
   `app.ddog-gov.com` and US2-FED for `us2.ddog-gov.com`.

Then ask an agent to run **check-access**.

For Audit Trail evidence, **Audit Trail** must be on: under **Organization
Settings › Audit Trail Settings**. Datadog keeps its events for 90 days unless
set shorter, so ask for that evidence within that time, or keep an archive of
it.

## What agents can do

- `monitors` lists the monitors, up to 1,000, optionally those whose name
  contains some text or with given service or custom tags. For each it gives
  its type, state, priority, the handles its message notifies, such as
  `@pagerduty-checkout` or `@slack-ops`, whether it alerts on missing data,
  how often it renotifies, and any downtime muting it now. It flags monitors
  that notify no one.
- `audit-trail` reads Audit Trail events over a period, 30 days by default,
  newest first, up to 1,000 at a time, optionally narrowed with Audit Trail's
  own search syntax, such as `@evt.name:Monitors @action:deleted` or
  `@asset.type:role`. For each it gives the time, who acted, any person a
  Datadog agent acted for, the action and what it acted on.
- `log-retention` lists each log index with how many days it keeps logs
  searchable and in all, with Flex logs; its filter, daily limit and active
  exclusion filters, which drop logs before they are kept; and the archives
  that keep logs longer, with their destination, encryption and state. Given a
  minimum, such as the 365 days a policy asks for, it flags indexes that keep
  logs fewer days.
- `incidents` searches the incidents declared in a period, a year by default,
  up to 500, newest first, with their severity, state, commander and milestones:
  detected, declared, customer impact start and end, and resolved, with the
  hours to detect, repair and resolve. It flags incidents not yet resolved or
  without a commander.
- `check-access` says whose token it is and tries each read once; see below.

## When something does not work

Ask an agent to run **check-access**. It first asks Datadog whose token it is,
which any token Datadog accepts may ask, and gives the account's name, email
and roles. It then lists one monitor, one Audit Trail event from the last day,
the log indexes and archives, and searches for one incident, and says for each whether it
works and, if not, what to change.

- **"did not accept the token"**: the token is wrong, has expired or was
  revoked, its service account is disabled, or it belongs to another site.
  Check that the site matches the address you open Datadog at.
- **"give the token the scope …"**: add that scope to the token, under the
  service account's **Access Tokens**, and make sure the service account's
  role holds the same permission.
- **"Audit Trail must also be on"**, or Audit Trail readable but empty: turn
  on Audit Trail under **Organization Settings › Audit Trail Settings**.
- **"the service account's roles also allow changes"**: give it only the Pion
  Evidence role. Datadog does not show a token its own scopes, so check them
  under **Organization Settings › Access Tokens**.
- **"rate limiting"**: wait before trying again.

## Revoking access

Revoke the token under **Organization Settings › Service Accounts**, on the
Pion service account, or under **Organization Settings › Access Tokens**. It
stops working within seconds.

## Caveats

- Datadog's incident search is in public beta. `incidents` reads it newest
  first, up to 2,000 incidents, and says when it could not reach the start of
  the period, which happens only when the period ends long ago.
- A monitor's notification handles are read from its message; a monitor can
  also notify through Datadog's notification rules, which are not read here.
- The tool needs a Service Access Token: on a site that does not offer them,
  it cannot be set up.

## What to check on a live account

These follow Datadog's documentation and published API description, but were
tested only against stand-ins:

- that a Service Access Token reaches the older v1 endpoints Pion reads, for
  monitors and log indexes, as Datadog says any authenticated call does;
- that Datadog answers a revoked or expired token with a refusal that
  check-access reports as such;
- that Audit Trail events carry who acted and on what in the attributes
  Datadog documents, such as `@usr.email`, `@action` and `@asset.type`.
