---
guides: [setup]
---

# GitLab

The **GitLab** and **Self-Managed GitLab** tools read one GitLab group as
audit evidence for change management and access: the group's security
settings and two-factor requirement, everyone with access and their role,
each project's branch protection and merge request approval rules, the merge
requests merged in a period with who approved them, and the group's audit
events. Agents use them for questions such as "can changes reach the main
branch without review?", "was every change in the audit period approved by
someone other than its author?" and "who holds Owner or Maintainer, and do
they all use two-factor authentication?", the populations and samples SOC 2
and ISO 27001 auditors ask for. They only read.

**GitLab** reads a group on GitLab.com; **Self-Managed GitLab** reads a group
on a GitLab your organisation runs, or GitLab Dedicated. The quick steps are
under **Setup Steps** in **Settings → Tools**. This guide explains them.

## How GitLab limits what Pion can do

Pion reads GitLab with an **access token**. It keeps the token in this Mac's
Keychain and sends it in GitLab's `PRIVATE-TOKEN` header, only to the GitLab
the tool names: `gitlab.com`, or your GitLab's host, over https. Every request
is a read of GitLab's REST API, under the group you name or a project the
group lists.

Two things limit what Pion reads, and both must allow a read:

- **The token's scope** says what it may do at all. Give it **`read_api`**
  alone: it reads the whole API and can change nothing, whatever the token's
  role.
- **The token's role in the group** says what it sees. Some reads need a
  higher role than others; the table below says which.

| What agents read | Least role in the group | GitLab plan |
| --- | --- | --- |
| The group's settings and two-factor requirement | Guest | Any |
| Members and their roles | Guest | Any |
| Members' two-factor status | **Owner** | Any, GitLab 19.4 or later |
| Projects and their protected branches | Reporter | Any |
| Merge requests and who approved them | Reporter | Any |
| Projects' approval rules and settings | Developer | Premium or Ultimate |
| The group's approval settings | **Owner** | Premium or Ultimate |
| Every user's audit events | **Owner** | Premium or Ultimate |

So give the token the **Owner** role with only the **`read_api`** scope: the
role lets it see what auditors ask for, and the scope keeps it from acting on
anything. Below Owner, audit events show only the token's own actions and
members' two-factor status is hidden; check-access says so.

**Which token.** A **group access token** belongs to the group, not to a
person, so it outlives staff changes; GitLab.com offers it with Premium or
Ultimate, and a self-managed GitLab with any licence. Without one, use a
**personal access token** of a GitLab user kept for Pion, made an Owner of
the group; never a person's own account.

**The token expires.** GitLab requires an expiry date, at most a year away
unless your administrator allows longer. When it passes, every read is
refused: make a new token and enter it again. Group Owners get an email a week
before.

## Setting it up

1. **Make the token.** In GitLab, open the group's **Settings › Access
   tokens**, at `https://gitlab.com/groups/<group>/-/settings/access_tokens`
   (or the same path after your own GitLab's address), and choose **Add new
   token**. Name it Pion, set an expiry date, choose the **Owner** role and
   only the **`read_api`** scope, and copy the token; it is shown only once.
   Without group access tokens, sign in as the user kept for Pion and open
   [User settings › Personal access tokens](https://gitlab.com/-/user_settings/personal_access_tokens?name=Pion&scopes=read_api),
   which fills in the name and scope, or
   `/-/user_settings/personal_access_tokens?name=Pion&scopes=read_api` after
   your own GitLab's address.
2. **Find the group.** For a top-level group, give its path from its
   address, such as `kestrel-labs` in `gitlab.com/kestrel-labs`. For a
   subgroup, give its numeric ID: on the group's overview page choose
   **Actions** (⋮) › **Copy Group ID**. Pion reads the group and its
   subgroups.
3. **Add the tool** with the token and the group, and for **Self-Managed
   GitLab** the host you open GitLab at, such as `gitlab.example.com`.

Then ask an agent to run **check-access**.

## What agents can do

- `group-settings` reads whether the group, or a group above it, requires
  two-factor authentication and its grace period; the group's visibility;
  who may create projects and subgroups; sharing, forking, IP and email
  domain restrictions; how new projects' default branches are protected; and
  the group's merge request approval settings, such as whether authors may
  approve their own merge requests, and which of them are locked or set for
  the whole instance.
- `members` lists everyone with access to the group, members inherited from
  groups above it and invited groups included, with their role, account
  state, when they were added, by whom and when their access expires. It
  counts members by role, can list only those with a role or above, such as
  Maintainer, and lists who has no two-factor authentication. Up to 2,000
  members at a time.
- `branch-protection` reads, for up to 100 of the group's projects at a
  time, each default branch and protected branch: who may push and merge,
  whether force push is allowed and code owners must approve, and whether
  pipelines must succeed to merge. It flags default branches left
  unprotected, open to direct pushes or to force pushes.
- `approval-rules` reads, for the same projects, each project's approval
  rules, how many approvals each needs from whom and for which branches, and
  its approval settings. It flags projects where no rule needs an approval,
  authors or committers may approve, approvals survive new commits, rules can
  be changed on each merge request, or a rule needs more approvals than it
  has approvers.
- `merged-changes` lists the merge requests merged in a period, 90 days by
  default, into any branch or one such as `main`, each with its author, who
  merged it and who approved it. It flags those merged with no approval,
  approved only by their author, or merged by their author. Up to 300 at a
  time.
- `audit-events` reads the group's audit events in a period, 30 days by
  default: who changed what and when, such as a role changed, a member
  removed or a protected branch changed. Up to 1,000 at a time.
- `check-access` tries each read once; see below.

Each result says when it stopped before reading everything, and how to read
the rest.

## When something does not work

Ask an agent to run **check-access**. It reads the group, says which token it
is, its scopes, when it expires and its role in the group, then tries
members, projects, protected branches, approval rules, a merged merge
request's approvals, the group's approval settings and its audit events, and
says for each whether it works and, if not, what to change. It also says the
GitLab version.

- **"did not accept the token"**: the token is wrong, expired or revoked, or
  its user was blocked. Make a new one.
- **"found no such group"**: check the group's path or ID, and that the
  token belongs to it, or its user is a member.
- **"may not read this"**: the token lacks `read_api` or the role that read
  needs, or the group's plan lacks the feature: see the table above.
- **"It also holds"**: the token has scopes beyond `read_api`, such as
  `api`, which can change GitLab. Make a new token with `read_api` alone and
  revoke this one.

## Revoking access

For a group access token, open the group's **Settings › Access tokens** and
choose **Revoke** next to it. For a personal access token, sign in as its
user, open **User settings › Personal access tokens** and choose **Revoke**.
Blocking or removing the user stops every token it has.

## Caveats

- **One group.** Each tool reads one group and its subgroups; add the tool
  again for another group. Projects shared into the group from elsewhere and
  archived projects are left out.
- **Approvals are what GitLab kept.** `merged-changes` reports everyone who
  approved, whether or not their approval was needed; GitLab Free has
  optional approvals only, so a merge request merged with none was allowed.
- **Times are UTC.** Periods are whole days in UTC.
- **Audit events** need Premium or Ultimate and, to see everyone's actions,
  the Owner role. GitLab keeps them indefinitely; Pion reads them newest
  first, a page at a time.
- **Two-factor status** comes only to a token with the Owner role, on GitLab
  19.4 or later.

