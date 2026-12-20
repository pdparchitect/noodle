---
guides: [setup]
---

# Fastly

Pion has three Fastly tools, each with an API token of its own:

- **Fastly Detection** reads what happened in one account: its event log,
  the client addresses Next-Gen WAF flagged and the requests it kept, the
  DDoS attacks Fastly's DDoS Protection saw, and the account's services. It
  wakes the agents it is assigned to for high-risk changes in the event log
  and for DDoS attacks. It only reads.
- **Fastly Audit** reads how the account is set up: whether two-factor
  authentication and SSO are required, users and their roles, every API and
  automation token, each service's backends, HTTPS, ACLs, VCL snippets and
  logging endpoints, TLS certificates and configurations, and Next-Gen WAF
  workspaces and rules. It only reads.
- **Fastly Containment** acts in the account: it blocks an IP address or
  network through a service's ACL or Next-Gen WAF and removes the blocks it
  made, purges cached content, rolls a service back to an earlier version,
  revokes API and automation tokens, and turns a Next-Gen WAF workspace to
  blocking. Every one of these waits for your approval.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

The pages they use, on manage.fastly.com:

- [Account › User management](https://manage.fastly.com/account/company/users),
  for each tool's user and role;
- [Account › Personal API tokens](https://manage.fastly.com/account/personal/tokens),
  signed in as that user, for its token;
- each service's configuration, to add the blocklist ACL Containment uses and
  to see what it did.

## Why API tokens, and not a sign-in

Fastly lets other apps in only with API tokens. Its own sign-in serves
Fastly's command-line tool alone; no other app can register to use it. So each
Pion tool takes a token, and the token's **scope** and its user's **role**
decide what it can do:

- A token never does more than the user who made it.
- Its scope limits it further. `global:read` only reads, whatever the user's
  role. `global` can do everything the user can. `purge_select` and
  `purge_all` only purge.
- A token can be limited to some services; by default it reaches them all.

| Tool | User's role | Token scope |
| --- | --- | --- |
| Fastly Detection | **Superuser** | `global:read` only |
| Fastly Audit | **Superuser** | `global:read` only |
| Fastly Containment | **Engineer**, with full access to the services it may act on; **Superuser** only if agents should revoke other people's tokens | `global` |

- **Only a superuser's token reads the event log and every user's API
  tokens.** The read-only tools need a superuser for that. Their
  `global:read` scope keeps them to reading. One user, such as
  pion-read@example.com, can make both tokens.
- **Automation tokens cannot replace these.** Fastly gives them the Engineer,
  User or Billing role, never Superuser, so they cannot read the event log.
- **check-access says when a token can do more than its tool needs.** On the
  read-only tools, any scope but `global:read` is flagged.
- **Give each token an expiry.** Fastly deletes a token that has gone unused
  for two years, even one set never to expire.

## The blocklist ACL Containment uses

Containment blocks addresses by adding entries to an ACL that the service's
VCL already denies. Adding and removing entries needs no new service version,
and takes effect within seconds. Pion never makes an ACL or changes VCL, so
make them once for each service Containment should protect:

1. In the service, clone the active version.
2. Under **ACLs**, add an ACL named `pion_blocklist`.
3. Under **VCL snippets**, add a snippet of type **recv**:
   `if (client.ip ~ pion_blocklist) { error 403 "Forbidden"; }`
4. Activate the version.

Agents can name another ACL your VCL already denies. Containment's `service`
operation says whether a service has `pion_blocklist`.

## What the watch wakes agents for

Detection checks every five minutes. It wakes agents for these changes in the
event log:

- tokens made;
- two-factor authentication turned off;
- users added, changed, removed or locked, and invitations sent;
- account settings changed;
- service access given or changed;
- logging endpoints added or changed;
- ACLs deleted;
- the legacy WAF turned off;
- Next-Gen WAF workspaces, rules, virtual patches and agent keys changed;
- TLS private keys uploaded;
- services deleted or moved;
- everything purged from a service.

It also wakes them for each DDoS attack. Version activations and other routine
configuration changes do not wake anyone. Agents read them with `event-log`.

## What each tool cannot do

- **No request logs.** Fastly's API has no request logs. A service streams
  them to its logging endpoints, which Audit lists. Next-Gen WAF keeps only
  some requests, mostly those with signals.
- **No last sign-in.** Fastly gives no user's last sign-in. The event log
  records sign-ins for 365 days.
- **Two-factor authentication is Fastly's own.** People who sign in through
  your SSO may show it off while your identity provider requires it.
- **Only what you have bought.** Next-Gen WAF, DDoS Protection and Platform
  TLS are read only where the account has them. Workspaces still on the
  legacy Signal Sciences dashboard are not reached.
- **One service version at a time.** Audit reads the active version unless
  asked for another, and each logging endpoint type Pion knows, one request
  each.
- **Some things only you can do.** Fastly's API cannot lock a user or reset
  their two-factor authentication: do that in the control panel. Containment
  can revoke their tokens.
- **Some actions cannot be undone.** A purge or a revoked token cannot be
  undone. Rolling back activates the whole earlier version, undoing every
  change since. Activating the version that was active undoes it.
- **Next-Gen WAF blocks are untested.** Blocking an address in Next-Gen WAF
  has not yet been tried on a live account. Check the rule in the control
  panel the first time.
