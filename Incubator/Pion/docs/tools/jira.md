---
guides: [setup]
---

# Jira

The **Jira** tool reads tickets from Jira Cloud as audit evidence: change,
incident and access-request tickets over a period, who moved each one through
its workflow and when, their Jira Service Management approvals with each
approver's decision, and how long each took to resolve. Agents use it for
questions such as "were the changes in the audit period approved before they
went live?" and "were incidents handled and closed?", the populations and
samples SOC 2 and ISO 27001 auditors ask for. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Jira limits what Pion can do

Pion reads Jira with an account's **email** and an **API token with scopes**.
It keeps them in this Mac's Keychain and sends them with HTTP Basic
authentication, only to Atlassian's API gateway, `api.atlassian.com`, at the
address of your site's Cloud ID. Atlassian takes a token with scopes only
there; a token without scopes is refused.

Two things limit what Pion reads, and both must allow a read:

- **The token's scopes** say what kinds of thing it may read at all.
- **The account's Jira permissions** say which projects and tickets it sees.
  A ticket in a project the account may not browse, or behind an issue
  security level it is not in, is left out of every result, as Jira leaves it
  out of any search.

Give Pion an account of its own, so its access can be set and revoked alone,
and so its reads are recorded under its own name:

| What | What to give |
| --- | --- |
| **Account** | A **service account**, under **Directory › Service accounts** in [Atlassian Administration](https://admin.atlassian.com), with the **User** role on Jira. Where your organisation has no service accounts, a dedicated user, such as `pion@example.com`. |
| **Token scopes** | `read:jira-work` (tickets, searches and their history), `read:jira-user` (the account itself, for check-access) and `read:servicedesk-request` (service requests and their approvals). No write scope. |
| **Jira permission** | **Browse projects** in each project to audit, through its permission scheme (**Settings › Issues › Permission schemes**, at `/secure/admin/ViewPermissionSchemes.jspa` after your site's address), or **Project settings › Access** in a team-managed project. |
| **Issue security** | Add the account to any issue security level whose tickets auditors sample. |
| **Approvals** | For Jira Service Management approvals, the account must be able to see the service project's requests. |

Don't give it **Edit issues**, **Transition issues**, **Administer projects**
or **Administer Jira**: these tools never change Jira. The token's read scopes
already keep Pion from changing anything, but check-access says when the
account holds any of them. For Edit issues and Transition issues, Jira also
counts rights the account would have only as a ticket's reporter or
assignee, so check-access says only that it may hold them.

**The token expires.** Atlassian lets a token live between 1 and 365 days, a
year by default. When it expires, every read is refused: create a new one and
enter it again.

**Scopes are fixed.** A token's scopes cannot be changed after it is made.
Where Atlassian's list does not offer `read:servicedesk-request`, choose the
granular `read:servicedesk:jira-service-management`,
`read:request.approval:jira-service-management` and `read:user:jira` instead,
or leave approvals out: the other reads work without them.

## Setting it up

1. **Make the account** and give it **Browse projects** in the projects to
   audit, as above.
2. **Create the token.** For a service account, open it in Atlassian
   Administration and choose **Create credentials › API token**. For a user,
   sign in as it at
   [id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens)
   and choose **Create API token with scopes**. Choose Jira and the three read
   scopes above, and copy the token; it is shown only once.
3. **Find the Cloud ID.** Signed in to Jira, open
   `https://<your-site>.atlassian.net/_edge/tenant_info` and copy the
   `cloudId` it shows. It also follows `/s/` in the address of your site's
   page in Atlassian Administration.
4. **Add the tool** with the account's email, the token and the Cloud ID.

Then ask an agent to run **check-access**.

## What agents can do

- `tickets` lists a population: every ticket matching a JQL filter, such as
  `project = CHG AND issuetype = Change`, created, resolved or updated in a
  period, with its type, status, reporter, assignee, when it was created and
  resolved, and the time it took. It also gives the median time to resolve.
  Up to 500 tickets at a time; a result that matched more says how to go on,
  with the same filter and the same days.
- `status-changes` reads, for up to 100 tickets of such a population, who
  moved each one into each status and when, and its assignee changes. It
  flags a ticket moved into a status named **Approved** by its own reporter
  or assignee.
- `ticket-history` reads one sampled ticket in full: every status and
  assignee change with who made it and when, which other fields changed, and
  its Jira Service Management approvals, each approver's decision and when
  the approval completed. It flags an approval given by the ticket's own
  reporter or assignee.
- `check-access` tries each read once; see below.

## When something does not work

Ask an agent to run **check-access**. It reads the account itself, searches
for one ticket created in the last 30 days, reads that ticket's history and
lists one service project, and says for each whether it works and, if not,
what to change. Then it says whether the account holds permissions that
change Jira.

- **"did not accept the email and API token"**: the token is wrong, expired
  or revoked; the email is not the account the token belongs to; the token
  has no scopes; or it lacks the scope that read needs, which Atlassian
  answers the same way. Create a new token with the three read scopes.
- **"may not read this"** or **"may browse no project"**: give the account
  **Browse projects** in the projects to audit.
- **"found no Jira at this Cloud ID"**: copy the Cloud ID again from
  `/_edge/tenant_info`.
- **"may not see service projects"**: approvals cannot be read; the rest
  still works.

A search that finds fewer tickets than expected is most often the account's
permissions, not missing tickets: check the projects' permission schemes and
issue security levels.

## Revoking access

For a service account, open it under **Directory › Service accounts** and
choose **Revoke** next to the token under **Credentials**; it can take up to
10 minutes to stop working. For a user, choose **Revoke** next to the token
at [id.atlassian.com › Security › API tokens](https://id.atlassian.com/manage-profile/security/api-tokens).
Deactivating the account stops every token it has.

## Caveats

- **Jira Cloud only.** Jira Data Center and Server are not reached.
- **Dates in a period are in the account's own time zone**, as Jira reads
  dates in JQL. Set the account's time zone to the one the audit uses.
- **Approvals are Jira Service Management's.** Approvals kept another way,
  such as a custom field or a comment, show only as field changes or not at
  all. Jira gives when an approval completed, not when each approver decided.
- **History is what Jira kept.** A ticket's history shows changes made in
  Jira; one whose history was cut by a migration or an import shows only
  what remains. `status-changes` reads up to 5,000 status and assignee changes
  at once, and `ticket-history` up to 1,000 changes of one ticket, unless an
  agent asks for everything; each says when it stopped short.
- **Moved tickets** keep their history, under their new key.

## What to check on a live account

These follow Atlassian's documentation, but were tested only against stand-ins:

- that a token with scopes sent with Basic authentication reaches every read,
  including Jira Service Management's;
- that Atlassian's list of scopes for a token offers
  `read:servicedesk-request`, or the granular scopes above;
- that a service account with the **User** role and **Browse projects** sees
  service requests and their approvals.
