---
guides: [setup]
---

# Linear Audit

The **Linear Audit** tool reads a Linear workspace for audit evidence. Agents use it
to build the population of changes or incidents tracked as issues, and to
show, for each issue sampled, who moved it through each state and when, who it
was assigned to, its labels, sub-issues, linked pull requests and comments.
They also list the teams with their workflow states, and the workspace's
members with their roles and its sign-in settings, for access reviews. It only
reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

The pages they use, on linear.app:

- **Settings › Administration › Members**
  ([linear.app/settings/members](https://linear.app/settings/members)), to
  invite Pion's user and see its role;
- **Settings › Administration › API**
  ([linear.app/settings/api](https://linear.app/settings/api)), to let members
  create API keys, and to see or revoke every key in the workspace;
- **Settings › Account › Security & access**
  ([linear.app/settings/account/security](https://linear.app/settings/account/security)),
  signed in as Pion's user, to create its key.

## How Linear limits what Pion can do

Pion reaches Linear's GraphQL API at `api.linear.app` with a **personal API
key**. It keeps the key in this Mac's Keychain and sends it in the
`Authorization` header, as it is, only to `api.linear.app`. Every request is a
query; Pion sends no changes.

Two things limit the key: the **user** it belongs to, and the **permissions**
chosen when it was made. Give Pion a user of its own, such as
`pion@example.com`, and a key that only reads:

| Setting | What to give |
| --- | --- |
| **Role** | **Member**, the least role that sees every public team and the workspace's member list. Not **Admin** or **Owner**: they can change the workspace. |
| **Teams** | Add the user to each **private** team whose issues are evidence. Private teams are hidden from everyone else. |
| **Key permissions** | **Read** alone, from the key's restricted permissions. Not full access, **Write**, **Admin**, **Create and update issues** or **Create comments**. |
| **Key teams** | All teams, or only the teams to read. |

A **Guest** sees only the teams it is added to and is not enough for the
member list. On Linear's Free plan every member is an admin, so the user has
more than it needs; the key's **Read** permission still keeps it to reading.

check-access says whose key it is and warns when its user is an admin, owner
or guest. Linear does not say through its API which permissions a key has, so
check them yourself: under **Settings › Account › Security & access**, Pion's
key should show **Read** alone.

**Members may need permission to make keys.** If the workspace does not let
members create API keys, an admin turns on **Member API keys** under
**Settings › Administration › API** first.

**Limits.** Linear allows 2,500 requests an hour for all of one user's keys
together, and refuses a single query that asks for too much. Each operation
sends one query, and `members` two on its first page.

## Setting it up

1. **Make the user.** An admin invites Pion's user as a **Member** under
   **Settings › Administration › Members**, and adds it to the private teams to
   read.
2. **Let members make keys**, if they may not yet, under **Settings ›
   Administration › API › Member API keys**.
3. **Create the key.** Signed in as that user, open **Settings › Account ›
   Security & access**, create a personal API key named Pion, choose restricted
   permissions with **Read** alone, and copy it. Linear shows it once.
4. **Add the tool** with the key.

Then ask an agent to run **check-access**.

## What agents can do

- `issues` lists issues by team key, label, workflow state type (triage,
  backlog, unstarted, started, completed, canceled or duplicate) and a window
  on when they were created, updated or completed: 90 days back from now when
  no window is given. Each has its state, dates, creator, assignee and labels.
  Archived issues are included, since Linear archives closed issues on its own
  after a time each team sets. Results come a page at a time, up to 100
  issues; the result says when more match and how to read the next page.
- `issue-history` reads one issue, such as `ENG-123`: every change of state,
  assignee, labels and priority with who made it and when, up to the last 250;
  its sub-issues, archived ones included; the pull requests and other links
  attached to it; and its oldest 20 comments, where approvals usually are,
  each cut to 500 characters.
- `teams` lists the teams the key may read, whether each is public, private or
  restricted, and its workflow states, such as a review state changes pass
  through.
- `members` lists the workspace's people with their role (owner, admin,
  member, guest or app), whether active, when added and when last seen, and
  can list only admins and owners or include disabled accounts. Its first page also gives
  the workspace's SAML and SCIM settings and the sign-in methods it allows.
- `check-access` tries the key once; see below.

Linear has no approval record of its own. Approval shows as an issue moving
into a review or approved state, a label such as `approved`, a comment, or the
review of a linked pull request, which the GitHub tool reads.

## When something does not work

Ask an agent to run **check-access**. It reads the key's own user and
workspace, then asks for one issue, one team and one member, and says what
works and, for what does not, what to change.

- **"did not accept the key"**: it is wrong, was revoked, or its user was
  suspended or removed. Create a new key and enter it again.
- **"may not read this"**: create the key again with **Read**, and with all
  teams or the teams to read; for a private team, add the user to it.
- **"rate limiting"**: wait before trying again.

An issue `issue-history` cannot find may be in a private team the user is not
in, or outside the teams the key is limited to.

## Revoking

Revoke the key under **Settings › Account › Security & access** as Pion's
user, or as an admin under **Settings › Administration › API**. Suspending
Pion's user under **Settings › Administration › Members** stops every key it
has.

## Caveats

- Linear's audit log of sign-ins and setting changes is open only to
  workspace owners on the Enterprise plan, so this tool does not read it.
- Some of the workspace's sign-in settings may be hidden from a Member; the
  `members` result then says so and lists the members alone.

These follow Linear's documentation and published schema, but were tested
only against stand-ins: check on a live workspace that a **Read** key reads
every operation, and that Linear refuses a wrong key as check-access expects.
