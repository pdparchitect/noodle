---
guides: [setup]
---

# 1Password

The **1Password** tool reads a 1Password Business account's audit events: who
joined, left, was suspended or reactivated, who was added to groups and given
vault access, changes to MFA, SSO, policies and the firewall, every sign-in
attempt and why the failed ones failed, and who filled, revealed, copied,
exported or shared items. Agents use it for evidence of SOC 2 readiness (CC6.1,
CC6.2, CC6.3, CC7.2) and ISO 27001 (A.5.15, A.5.16, A.5.17, A.5.18, A.8.2,
A.8.5, A.8.15), and in an investigation, to see failed sign-ins and who used
the passwords involved. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## What it needs

- A **1Password Business** or **Enterprise Password Manager** account. 1Password
  Teams has no Events API.
- Someone who may manage integrations: an owner, an administrator, or a member
  of the Security group.

## How 1Password limits what Pion can do

Pion reaches 1Password through an **Events reporting OAuth application**: a
client ID and client secret made under **Integrations** in 1Password.com. Pion
keeps them in this Mac's Keychain and sends them only to your region's token
address, such as `https://api.1password.com/v1/oauth/token`, to get an access
token that lasts 15 minutes. It sends only that token, as
`Authorization: Bearer …`, with each read to the same host's audit events,
`https://api.1password.com/v3/accounts/-/audit-events`.

An application's access is the scopes it was made with. Pion needs one:

| Scope | Shown as | Why |
| --- | --- | --- |
| `audit-events.view` | View audit events | Needed. Reads the account's audit events, which include sign-in attempts and item usage. It changes nothing and reveals no passwords: an item-usage event names the item and vault, never its contents. |

Give the application no other scope. 1Password sets an application's scopes
when it is made. It returns them with each token, but Pion does not read them
yet, so it cannot warn you about extra ones: look at the application under
**Integrations**. To change its scopes, make a new application.

**Keep the application for Pion alone**, so revoking it stops Pion and nothing
else.

**To revoke Pion's access**, open
[Integrations](https://start.1password.com/integrations/), choose Pion's
application and **Revoke integration**. That ends its client secret and every
token it holds at once. Rotating the client secret is not enough for that:
1Password keeps the old secret working for 6 hours after a rotation.

## Setting it up

1. **Open the directory.** Sign in to 1Password.com and open
   [Integrations › Directory](https://start.1password.com/integrations/directory).
   If the link does not reach your account, add `/integrations/directory` to
   the address you sign in at, such as `kestrel.1password.eu`.
2. **Make the application.** Choose **Events reporting**, then **Continue with
   OAuth**. Name it Pion and check that **Scopes** has **View audit events**
   and nothing else. 1Password chooses the client credentials grant for you.
   Choose **Next**.
3. **Copy the credentials.** Copy the **Client ID** and **Client Secret**.
   1Password shows the secret only once; you may also save it in a vault.
4. **Add the tool** with both, and choose the region your account signs in at:
   1Password.com, 1Password.ca, 1Password.eu or ent.1password.com. A token
   works only in the region that issued it.

Then ask an agent to run **check-access**.

## What agents can do

- `admin-changes` lists the changes made in a period, with who made each and
  when, in one area or all:
  - **people**: users provisioned, joining, activated, suspended, reactivated
    or deleted, invitations, password, Secret Key and recovery changes, and
    devices;
  - **access**: group membership, vault access granted, changed or revoked
    with the rights given, service accounts and their tokens, and OAuth
    applications;
  - **settings**: MFA, SSO, policies, the firewall, verified domains, account
    settings and integrations.

  Changes to the Owners, Administrators, Recovery, Security and Provision
  Managers groups are flagged and listed first. Give an email to keep to one
  person, or an action such as `user.suspend` to keep to one kind of change.
- `sign-in-attempts` counts every sign-in attempt in a period by outcome, and
  lists the failed, timed-out and firewall-reported ones with the person, the
  reason (such as a wrong password or second factor), the stage, the city,
  country and IP address, and the app, together with lockouts. It also says who
  failed most and from which countries.
- `item-usage` counts who used items in a period, in one vault or by one
  person, and by what they did: filled, revealed, copied, exported, shared,
  edited or created. Ask for the sensitive ones alone, reveals, copies,
  exports, shares and grants to autofill agents, to sample a vault holding
  production or finance credentials.
- `check-access` reads the newest event once; see below.

## When something does not work

Ask an agent to run **check-access**. It reads one event, names the account
the application belongs to, and says what to change if it cannot.

- **"did not accept the token"**: the client secret was rotated, the
  application was revoked, or the region is not your account's. Choose the
  right region, or make a new application, and enter its client ID and secret
  again.
- **"may not read audit events"**: the application lacks **View audit
  events**, or the account is not on Business or Enterprise Password Manager.
  Make a new Events reporting application with that scope alone.
- **"limiting requests"**: every integration of the account shares 600
  requests a minute and 30,000 an hour. Wait a minute.

## Caveats

- 1Password keeps events for **120 days** for the API. For an audit period
  longer than that, download older events from the audit log in 1Password.com.
- 1Password records **sign-in attempts from 28 October 2026** and item usage in
  shared vaults from 9 July 2026, and in Employee vaults from 28 August 2026, in
  these events. Earlier ones are not there.
- A period is matched against when 1Password **stored** each event, which can
  come after it happened. Each event shows when it happened.
- 1Password returns every kind of event in one stream, so each tool reads the
  whole period and keeps its own. A read stops after 20,000 events, unless an
  agent asks for everything, and says the time to ask again from.
- Groups are flagged as privileged by their names, where 1Password names the
  group in the event.

## What to check on a live account

These follow 1Password's Events API reference, but were tested only against
stand-ins:

- that 1Password issues a token when the client ID and secret are sent in the
  request body, which its reference allows as an alternative to a Basic
  header;
- that sign-in events carry their stage, and group events the group's name,
  where the reference says a target's own details go.
