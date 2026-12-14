---
guides: [setup]
---

# Bitbucket

The **Bitbucket** tool reads one Bitbucket Cloud workspace as audit evidence:
its settings and every repository with its visibility, who belongs to the
workspace and who owns it, what protects each repository's main branch, and
the pull requests merged over a period with who wrote, approved and merged
each. Agents use it for questions such as "were the changes in the audit
period reviewed and approved before they were merged?", "can anyone push
straight to the main branch?" and "who administers our source code?", the
change-management and access evidence SOC 2 and ISO 27001 auditors ask for.
It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Bitbucket limits what Pion can do

Pion reads Bitbucket with an Atlassian account's **email** and an **API token
with scopes**. It keeps them in this Mac's Keychain and sends them with HTTP
Basic authentication, only to `api.bitbucket.org`. Bitbucket no longer takes
app passwords. Its repository, project and workspace access tokens are not
used: Bitbucket does not let them read who holds which permission.

Two things limit what Pion reads, and both must allow a read:

- **The token's scopes** say what kinds of thing it may read at all.
- **The account's Bitbucket permissions** say which repositories it sees. A
  private repository the account has no access to is left out of every
  result, as Bitbucket leaves it out.

Give Pion an account of its own, so its access can be set and revoked alone:

| What | What to give |
| --- | --- |
| **Account** | A dedicated Atlassian account, such as `pion@example.com`, added to the workspace as a **member**, not an owner. |
| **Repository permission** | **Read** on each repository to audit, through a user group under **Workspace settings › User groups** (`bitbucket.org/<workspace>/workspace/settings/groups`), or on each repository under **Repository settings › Repository permissions** (`bitbucket.org/<workspace>/<repository>/admin/permissions`). |
| **Token scopes** | `read:workspace:bitbucket` (the workspace and its members' roles), `read:repository:bitbucket` (repositories) and `read:pullrequest:bitbucket` (pull requests and their approvals). No write, admin or delete scope. |
| **Branch restrictions, optional** | `admin:repository:bitbucket` as well, and **Admin** on each repository whose restrictions you want read. |

**Branch restrictions need admin access.** Bitbucket shows a repository's
branch restrictions only to a token with the `admin:repository:bitbucket`
scope whose account has **Admin** on that repository. That access could also
change the repository's settings; Pion only reads them. If you would rather
not give it, leave both out: everything but **branch-restrictions** still
works, and the restrictions can be checked by hand under **Repository
settings › Branch restrictions**, at
`bitbucket.org/<workspace>/<repository>/admin/branch-restrictions`.

**The token expires.** Atlassian makes every token expire, at most a year
after it is made. When it expires, every read is refused: create a new one and
enter it again.

**Scopes are fixed.** A token's scopes cannot be changed after it is made:
to add or remove one, create a new token.

## Setting it up

1. **Make the account** and give it **Read** on the repositories to audit, as
   above.
2. **Create the token.** Signed in as the account, open
   [id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens),
   choose **Create API token with scopes**, name it and set its expiry,
   choose **Bitbucket**, and choose the three read scopes above, adding
   `admin:repository:bitbucket` only if you want branch restrictions read.
   Copy the token; it is shown only once.
3. **Find the Workspace ID**: the part after `bitbucket.org/` in the
   workspace's address, such as `kestrel` in `bitbucket.org/kestrel`.
4. **Add the tool** with the account's email, the token and the Workspace ID.

Then ask an agent to run **check-access**.

## What agents can do

- `repositories` reads the workspace's settings, whether it keeps every
  repository private, whether forks stay inside it and whether commits must
  be signed, and lists every repository the account sees, public ones first,
  with its project, main branch, fork policy and when it was created and
  last updated. Up to 1,000 at a time.
- `members` lists who belongs to the workspace and their role, owners first,
  with when each was added and last active where Bitbucket still gives it.
- `branch-restrictions` reads what protects the main branch of one
  repository, or of up to 25 of the most recently updated: how many
  approvals a merge needs, who may push and merge, whether force pushes and
  deletion are blocked, and whether merge checks are enforced or only warn.
  It leads with repositories that have gaps, and lists every restriction.
- `merged-pull-requests` lists one repository's pull requests merged in a
  period, each with its author, who merged it and when, its branches, and who
  approved it and when. It flags those merged without another person's
  approval, approved by their own author, or merged by their own author. Up
  to 100 at a time.
- `check-access` tries each read once; see below.

## When something does not work

Ask an agent to run **check-access**. It reads the workspace, lists a few
members and repositories, then reads one repository's merged pull requests
and its branch restrictions, and says for each whether it works and, if not,
what to change. It also says whose token it is and their role in the
workspace, and warns when that role could change the workspace.

- **"did not accept the email and API token"**: the token is wrong, expired
  or revoked; the email is not the account the token belongs to; the token
  has no Bitbucket scopes; or it is an app password. Create a new token with
  the read scopes.
- **"the token lacks this read's scope"**: create a new token with all three
  read scopes, and check the account has **Read** on the repositories.
- **"found no such workspace"**: check the Workspace ID, and that the account
  is a member of the workspace.
- **"Branch restrictions (optional)"**: the token has no
  `admin:repository:bitbucket`, or the account is not an admin of the
  repository. Everything else still works.

## Revoking access

Signed in as the account, choose **Revoke** next to the token at
[id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens).
Removing the account from the workspace's user groups, or deactivating it,
stops every token it has from reading the workspace.

## Caveats

- **Bitbucket Cloud only.** Bitbucket Data Center and Server are not reached.
- **Merge checks only warn without Premium.** On the Free and Standard plans,
  a required number of approvals is a warning: anyone with write access can
  still merge. Only Premium's **Prevent a merge with unresolved merge checks**
  blocks the merge, and branch-restrictions says whether it is on.
- **An author can approve their own pull request.** Bitbucket does not count
  that approval towards the required number, and merged-pull-requests flags
  it.
- **Periods are in UTC.** A pull request is counted in the period it was
  merged, by Bitbucket's own time.
- **Dates added and last active** are given only for workspaces Bitbucket
  still administers itself; a workspace administered in Atlassian
  Administration keeps them there.
- **Approvals are what Bitbucket kept.** An approval withdrawn before the
  merge is not shown.

## What to check on a live account

These follow Atlassian's documentation, but were tested only against stand-ins:

- that an API token with scopes sent with Basic authentication reaches every
  read;
- that a workspace member with **Read** on a repository may list the
  workspace's members and their roles;
- that Bitbucket refuses branch restrictions without
  `admin:repository:bitbucket` with a 401 or 403, and shows them with it to
  a repository admin.
