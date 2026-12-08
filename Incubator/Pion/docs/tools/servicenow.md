---
guides: [setup]
---

# ServiceNow

The **ServiceNow** tool reads one ServiceNow instance's change requests and
their approvals, its incidents, and the active users who no longer sign in.
Agents use it to gather evidence for an audit, such as SOC 2's change
management and incident response or ISO 27001's change, incident and access
controls: the population of changes in a period, who approved a sampled
change and when, how quickly incidents were resolved, and accounts that
should perhaps be turned off. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How ServiceNow limits what Pion can do

Pion reads through ServiceNow's **Table API** as a **user of its own**, with
its user ID and password. It keeps them in this Mac's Keychain and sends them
with HTTP Basic authentication, only to the instance you name, such as
`kestrel.service-now.com`. To revoke them, set a new password on the user,
turn off **Active** on it, or lock it out.

The user's **roles** decide what Pion reads, and ServiceNow leaves out every
record and field they do not allow. Give the user only these:

| Role | Why |
| --- | --- |
| **sn_change_read** | Reads every change request. |
| **sn_incident_read** | Reads every incident. |
| **snc_read_only** | Keeps the user read-only, whatever other role it is given later. |

These roles come with the **ITSM Roles** plugins, active by default on new
instances. Where they are missing, give **itil** instead: it can also change
records, but **snc_read_only** stops that. Don't give it **admin**: it reads
far more than these tools need, even when kept read-only.

**Approvals and last sign-in.** ServiceNow does not document whether
**sn_change_read** reads change approvals, or which roles read a user's last
sign-in. check-access tries both. ServiceNow seldom refuses a table outright:
it leaves out the records the user may not read, so check-access marks a table
readable only when it read a record from it, and says it cannot tell when the
table is empty. If approvals are refused, give **itil**,
with **snc_read_only**, or have an administrator add a read access control on
the **sysapproval_approver** table for the user's role. If users' last sign-in
is refused, have an administrator let the user's role read the **sys_user**
table and its **last_login_time** field.

**Make it a machine user.** Setting **Identity type** to **Machine**, or
ticking **Web service access only** on older releases, means the user can
never sign in to ServiceNow's web pages, only reach its APIs. An instance that
sends every sign-in through single sign-on or multi-factor authentication
must leave this user out of that, or its password is turned down.

**Its time zone is UTC.** ServiceNow reads the days you ask about, and gives
dates, in the user's own time zone. Set the user's **Time zone** to **GMT**, so
both are UTC.

## Setting it up

1. **Make the user.** Signed in as an administrator, open
   `/sys_user.do?sys_id=-1` after your instance's address, such as
   `https://kestrel.service-now.com/sys_user.do?sys_id=-1`. Give a **User
   ID** such as `pion.integration`, set **Identity type** to **Machine**, or
   tick **Web service access only**, and set **Time zone** to **GMT**. Save it,
   choose **Set Password**, and keep the password.
2. **Give it its roles.** On the user's **Roles** tab, choose **Edit…** and
   add **sn_change_read**, **sn_incident_read** and **snc_read_only**. If the
   first two are missing, check that the ITSM Roles plugins are active under
   **System Definition › Plugins**, at `/v_plugin_list.do`, or give **itil**
   instead.
3. **Add the tool** with the instance's address, such as
   `kestrel.service-now.com`, the user ID and the password.

Then ask an agent to run **check-access**.

## What agents can do

- `change-requests` lists the change requests closed, or opened, in a period,
  the last 90 days when none is given, with each one's type, risk, approval,
  state, who requested it and who it was assigned to, and when it was planned,
  worked and closed. It names the normal and emergency changes that were closed
  without approval. Standard changes are approved in advance, so they are left
  out of that.
- `change-approvals` reads one change's approvers, each one's decision, when
  they were asked, and when the approval last changed, which for a decided one
  is when it was decided. It names anyone who approved a change they requested.
- `incidents` lists the incidents opened in a period, of a priority or more
  urgent if asked, with their state and category, who they were assigned to,
  and when each was opened, resolved and closed, with the hours to resolve.
- `inactive-users` lists the active users made before a cut-off, 90 days ago
  unless asked otherwise, who have not signed in since or never have, longest
  first. Users that only reach the APIs are marked: they may never show a sign-in.
- `check-access` tries each table once; see below.

Each list shows up to 100 records at a time, or as many as 200 if asked, and
says how many ServiceNow counted, so an agent can read the next page and record
the whole population.

## When something does not work

Ask an agent to run **check-access**. It reads one record of change requests,
approvals, incidents and users, and says for each whether that works and, if
not, which role to give. It then lists the user's roles, where ServiceNow lets
it read them, and warns when a role may change ServiceNow and the user is not
kept read-only.

- **"did not accept the user ID and password"**: they are wrong, the password
  was changed or expired, or the user is locked out or inactive. Set a new
  password and enter both again.
- **"may not read"**: give the role it names. **"counts … but let the user
  read none"** means the same: ServiceNow found records but hid them all.
- **"nothing to read"**: the table is empty, so check-access cannot tell
  whether the user may read it. Run it again once there are records.
- **"did not let the user read its own roles"**: check the user's **Roles**
  tab yourself for anything beyond the three above.
- **"rate limit"**: an administrator's rate limit rule holds the user back.
  Wait, or raise the limit under **System Web Services › REST › Rate Limit
  Rules**, at `/sys_rate_limit_rules_list.do`.

## Caveats

- **Records the user may not read are left out without a word.** A list that
  seems short may be the user's roles, not a missing record. ServiceNow counts
  and pages before it leaves them out, so a page can show fewer records than
  asked for while more remain. Each list says when that happened and still
  gives the right offset for the next page; `change-approvals` says when a
  change's approvals were all hidden, rather than reporting none.
- **Approval dates** are when each approval record last changed: a comment
  added after the decision moves it.
- A change request's **approval** says where its approval stands now; the
  approvals themselves show who decided and when.

## What to check on a live account

These follow ServiceNow's documentation, but were tested only against
stand-ins:

- that **sn_change_read** reads approvals, or which role does on your
  instance;
- that the user's role may read **last_login_time**, and that ServiceNow
  records a sign-in for users who sign in to its web pages;
- that dates come back in UTC with the user's time zone set to **GMT**;
- that the user may read its own roles, which check-access lists;
- that ServiceNow's count includes the records it hides, which is how Pion
  tells a hidden record from a missing one.
