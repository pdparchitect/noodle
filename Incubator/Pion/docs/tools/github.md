---
guides: [setup]
---

# GitHub

Pion has three GitHub tools, each for one organisation:

- **GitHub Detection** reads what happened in the organisation: its audit log,
  members, owners, outside collaborators and teams, and its open secret
  scanning, code scanning and Dependabot alerts, which it watches. It only
  reads.
- **GitHub Audit** reads how the organisation is set up and what its
  repositories hold: its security settings, members without two-factor
  authentication, the other GitHub Apps installed, webhooks, each repository's
  secret scanning, push protection and branch rules, deploy keys, fine-grained
  personal access tokens, GitHub Actions settings and runners, deployment
  environments, secret and variable names, SAML credential
  authorizations, its repositories, their workflow runs and the checks on
  their commits, and its security alerts. With your approval it gives agents a
  token to clone the code and analyse it. It only reads.
- **GitHub Containment** acts in the organisation: it removes members and
  outside collaborators, blocks users, demotes owners, takes people off teams,
  cancels invitations, revokes fine-grained tokens and SAML authorizations,
  deletes deploy keys, disables webhooks and Actions, cancels workflow runs,
  and reports leaked GitHub tokens to GitHub. Every one of these waits for your
  approval, and Pion records what undoing it takes before it acts.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

The pages they use, on github.com:

- the organisation's **Settings › Developer settings › GitHub Apps**, to
  register each tool's App;
- the App's page, to **Install App** on the organisation;
- the organisation's **Settings › GitHub Apps**, to see an installation's
  permissions, approve new ones, or suspend another App;
- **Settings › People**, to see or invite members back.

## How GitHub limits what Pion can do

Each tool signs in through a **private GitHub App** your organisation
registers itself; Pion ships none. A private App can be installed only on the
account that owns it, and only that account's members can sign in through it.

What a tool can read or do is what three things allow together, and only
where all three agree:

- **The App's permissions are the ceiling.** A GitHub App has no scopes: its
  registration lists, for each kind of thing, **No access**, **Read-only** or
  **Read and write**. Detection's and Audit's Apps hold only read
  permissions, so nothing signed in through them can change the organisation,
  whoever signs in.
- **The installation decides where.** The App reaches only the organisation
  it is installed on, and only the repositories chosen at install. Before it is
  installed, a sign-in sees no more than anyone on GitHub can: public
  repositories and public members.
- **The person's role is the last limit.** The sign-in acts as the person who
  enters the code, and never gets more than they have. See
  [Roles each tool needs](#roles-each-tool-needs).

About signing in:

- **Signing in uses a code**, GitHub's device flow, which needs only the App's
  Client ID and no client secret. Pion shows the code and opens GitHub, where
  you enter it.
- **Sign-ins last.** GitHub gives the App an access token for eight hours and a
  refresh token for six months; Pion renews the access token on its own,
  without a secret, and keeps each new pair. After six months unused, or when
  the App is uninstalled or its authorization revoked, connect the tool again.
- **SAML single sign-on.** If the organisation enforces it, sign in to GitHub
  through your identity provider before entering the code, or the
  organisation's resources stay hidden from the sign-in.

Pion takes no personal access token. A token you make acts as you, with
everything you can do, wherever you are a member; an App's sign-in can do no
more than the App's read-only permissions allow, on the repositories the
organisation chose.

Pion reaches only `api.github.com`, and every request names the organisation:
a repository is always one of the organisation's own, and Pion refuses a
repository of any other owner before sending anything.

- **Removing a tool** in **Settings → Tools** forgets its sign-in. To end it at
  GitHub, revoke the App's authorization under your **Settings › Applications ›
  Authorized GitHub Apps**, or uninstall the App.

## Registering the Apps under the organisation

Register each App under the organisation, from the organisation's **Settings
› Developer settings › GitHub Apps**, not under your own account. An App
registered under your account with **Only on this account** can be installed
only on your account, and cannot even be requested for the organisation.

Who can do what:

| Step | Who can |
| --- | --- |
| Register an App under the organisation | an owner, or someone an owner gave the **App Manager** organisation role |
| Change an App's settings or permissions | an owner, the App Manager role, or an App manager of that one App |
| Install the App on the organisation, or approve new permissions | an owner only |
| Request the install | any member; an owner approves it under the organisation's **Settings › GitHub Apps** |

If you are not an owner, either:

- ask an owner for the **App Manager** role, under the organisation's
  **Settings › Organization roles › Role assignments**, register the Apps
  yourself, then ask the owner to install them; or
- ask an owner to register and install the Apps, and send you each one's
  Client ID.

If you already registered an App under your own account, transfer it to the
organisation from the App's **Advanced** settings; an owner of the organisation
accepts the transfer and installs it. Once it is installed, run
check-access again; you need not connect again.

## The three Apps' permissions

Under **Permissions** when registering each App, give only these and leave
every other at **No access**.

**Pion Detection**, every one **Read-only**:

| Section | Permission | What reads it |
| --- | --- | --- |
| Repository | Code scanning alerts | security alerts |
| Repository | Dependabot alerts | security alerts |
| Repository | Metadata | GitHub requires it |
| Repository | Secret scanning alerts | security alerts |
| Organization | Administration | audit log |
| Organization | Members | members, owners, outside collaborators, teams |

**Pion Audit**, every one **Read-only**:

| Section | Permission | What reads it |
| --- | --- | --- |
| Repository | Actions | workflow runs, jobs, deployment environments and protection rules |
| Repository | Administration | deploy keys |
| Repository | Checks | check runs on a commit, and what a failed job reported |
| Repository | Code scanning alerts | security alerts |
| Repository | Commit statuses | statuses on a commit |
| Repository | Contents | cloning the code with the temporary token |
| Repository | Dependabot alerts | security alerts |
| Repository | Environments | environment secret and variable inventories |
| Repository | Metadata | repositories and their branch rules (GitHub requires it) |
| Repository | Secret scanning alerts | security alerts |
| Repository | Secrets | repository secrets and organisation secrets available to the repository |
| Repository | Variables | repository variables and organisation variables available to the repository |
| Organization | Administration | App installations, code security configurations, Actions policy, SAML authorizations |
| Organization | Members | members, owners, outside collaborators, teams, two-factor filters |
| Organization | Personal access token requests | pending fine-grained token requests |
| Organization | Personal access tokens | fine-grained tokens with access |
| Organization | Secrets | organisation secret names, dates and repository access |
| Organization | Self-hosted runners | self-hosted runners |
| Organization | Variables | organisation variable names, dates and repository access |
| Organization | Webhooks | webhooks |

**Already using Pion Audit?** Open its **Permissions & events**. For a full
Actions inventory, set **Environments**, **Secrets** and **Variables** under
**Repository permissions** and **Secrets** and **Variables** under
**Organization permissions** to **Read-only**. Save, have an owner approve
the changes under **Settings › GitHub Apps › Configure**, then run
**check-access** on GitHub Audit. Detection and Containment need no changes.

Grant only the scopes you want reviewed. GitHub never returns stored Actions
secret values. It does send variable values to Pion, which leaves them out of
the inventory. Approved temporary credentials can read those values directly,
including environment variables through **Environments**.

Contents lets the token agents are given read the code of every repository
the App is installed on, so install Pion Audit only on the repositories agents
should read.

**Pion Containment**:

| Section | Permission | Access | What it is for |
| --- | --- | --- | --- |
| Repository | Actions | Read and write | cancelling workflow runs |
| Repository | Administration | Read and write | deploy keys, adding collaborators back, a repository's Actions setting |
| Repository | Metadata | Read-only | finding the repositories an outside collaborator reaches |
| Organization | Administration | Read and write | the organisation's Actions setting, SAML authorizations |
| Organization | Blocking users | Read and write | blocking and unblocking |
| Organization | Members | Read and write | members, owners, outside collaborators, invitations, teams |
| Organization | Personal access tokens | Read and write | revoking fine-grained tokens |
| Organization | Webhooks | Read and write | disabling and enabling webhooks |

Also when registering each App: leave **Callback URL** empty, untick
**Webhook › Active** (Pion receives no events), tick **Enable Device Flow**,
keep **Expire user authorization tokens** ticked, and choose **Only on this
account**. Then install it on the organisation, for **All repositories** or
only those Pion should reach: the App sees nothing in a repository it is not
installed on.

Keep the three Apps apart. Containment's App can write, so giving Detection or
Audit its permissions would let a read-only tool change the organisation; and
Audit's App can read code, which an investigation's tool does not need.

## Roles each tool needs

Each tool can do no more than the person who signs in can. GitHub offers two
roles that matter here: **security manager**, which reads every repository,
its alerts and its security settings without changing anything, and
**owner**, which can do everything. GitHub has no read-only role for the
organisation's own settings; on Enterprise Cloud an owner can make a custom
organisation role from GitHub's fine-grained permissions, which covers some of
them. **check-access** says who signed in, their role, and which reads or
actions their role leaves out.

**GitHub Detection**: a security manager, or an owner for the audit log.

| Read | Who can |
| --- | --- |
| `audit-log` | an owner, on Enterprise Cloud |
| `security-alerts` | an owner or security manager |
| `people`, `teams` | any member |

**GitHub Audit**: a security manager for reviewing repositories; an owner for
reviewing the organisation's settings.

| Read | Who can |
| --- | --- |
| `repositories`, `workflow-runs`, `workflow-run`, `commit-checks`, `environments`, cloning code | anyone who can read the repository; a security manager reads every one |
| `actions-inventory` on a repository or environment | a collaborator with access to that repository's Actions secrets or variables |
| `actions-inventory` on the organisation | someone with access to the organisation's Actions secrets or variables |
| `security-alerts`, code security configurations in `org-settings` | an owner or security manager |
| `repo-security` | an owner, a security manager or the repository's admin; any member sees branch rules |
| `deploy-keys` | an owner or the repository's admin |
| `org-settings`, `members-without-2fa`, `app-installations`, `webhooks`, `fine-grained-tokens`, `actions-settings` | an owner |
| `credential-authorizations` | an owner, on Enterprise Cloud with SAML single sign-on |
| `people`, `teams` | any member |

Deploy keys need admin on each repository. The **All-repository admin** role
gives it, but it can also change every repository, which a review does not
need; leave deploy keys to an owner instead.

**GitHub Containment**: an owner. A repository's admin can contain one
repository, and someone who can write to it can cancel its runs.

| Action | Who can |
| --- | --- |
| `remove-member`, `reinstate-member`, `remove-outside-collaborator`, `restore-collaborator`, `cancel-invitation` | an owner |
| `block-user`, `unblock-user`, `demote-owner`, `restore-owner` | an owner |
| `revoke-fine-grained-token`, `revoke-sso-credential`, `disable-webhook`, `enable-webhook` | an owner |
| `disable-actions`, `enable-actions` for the whole organisation | an owner |
| `disable-actions`, `enable-actions` for one repository, `delete-deploy-key`, `restore-deploy-key` | an owner or the repository's admin |
| `remove-from-team`, `restore-team-membership` | an owner or the team's maintainer |
| `cancel-workflow-run` | anyone who can write to the repository |
| `report-leaked-token` | anyone: it is sent without signing in |

A common split: a security manager connects GitHub Detection and GitHub Audit
for day-to-day work, and an owner connects GitHub Containment and runs Audit's
owner-only reads when they are needed.

## Plans

| What | Needs |
| --- | --- |
| Audit log | GitHub **Enterprise Cloud**, an owner |
| SAML credential authorizations, reading and revoking | **Enterprise Cloud** with SAML single sign-on, an owner |
| Secret scanning and push protection on private repositories | GitHub's paid **Secret Protection** (Team or Enterprise Cloud) |
| Code scanning on private repositories | GitHub's paid **Code Security** (Team or Enterprise Cloud) |
| Branch rules on private repositories | Team or Enterprise Cloud |

Everything else works on every plan.

## Optional temporary credentials

All three GitHub tools offer `temporary-credentials`. With your sidebar approval,
Pion renews the connected user's expiring access token and saves the new token
privately for direct API calls. The refresh token stays in Pion.
A sign-in without a usable refresh token cannot complete this operation.

Limit the GitHub App's permissions, installations and repository access, and
the connected user's membership. Those limits govern direct calls; Pion's
organisation selector and operation list do not. No extra token-creation
permission is needed for this renewal, and it does not create a personal
access token or an installation token. There is no separate Pion minting
switch: decline the request to keep the investigation within the adapter.

GitHub Audit's token is how agents read code: they clone a repository with
`git`, giving the token as the password of the user `x-access-token`, never in
the repository's address. It reaches only the repositories Pion Audit is
installed on, and expires within eight hours. The same token fetches a
workflow job's whole log.

## What agents can do

GitHub Detection:

- `audit-log`: the audit log, newest first, by GitHub's search phrase, such as
  `actor:mallory action:repo.destroy`.
- `people`: members, which are owners, and outside collaborators.
- `teams`: teams, with their members and parent team.
- `security-alerts`: open secret scanning, code scanning and Dependabot alerts,
  newest first, with whether a leaked secret is still valid, for the
  organisation or one repository.
- **check-access**: see [When something does not work](#when-something-does-not-work).

GitHub Audit, besides `people`, `teams` and `security-alerts`:

- `org-settings`: whether two-factor authentication is required, the base
  repository permission, what members may create, fork, delete and invite,
  web commit sign-off, deploy keys, and the code security configurations that
  set up secret scanning and push protection. GitHub shows most of these only
  to an owner; the result says which were hidden.
- `members-without-2fa`: members and outside collaborators without two-factor
  authentication, or with a method GitHub counts as insecure. Refused unless
  the signed-in person is an owner, as GitHub filters only for owners.
- `app-installations`: other GitHub Apps installed on the organisation, those
  that write to administration, contents, members, workflows or secrets, or
  reach every repository, first.
- `webhooks`: where the organisation sends its events: each hook's host only,
  its events, and whether it skips TLS verification, uses plain HTTP, has no
  secret or sends every event.
- `repo-security`: each repository's secret scanning and push protection,
  private and internal repositories without them first, and the rules on the
  default branch of the most recently pushed repositories (30 unless asked
  for up to 100).
- `deploy-keys`: deploy keys of one repository, or of the most recently pushed
  ones, keys that can write first.
- `fine-grained-tokens`: fine-grained tokens with access to the organisation,
  and requests waiting, those that write, never expire or reach every
  repository first.
- `actions-settings`: which repositories may run Actions and which actions,
  the `GITHUB_TOKEN`'s default permissions, whether workflows may approve pull
  requests, and self-hosted runners.
- `environments` lists a repository's deployment environments, required
  reviewers, wait times, self-review and administrator bypass settings. Name
  one environment to include its branch and tag patterns and custom rules.
  If GitHub refuses part of the review, the rest still appears.
- `actions-inventory` lists either secrets or variables by name and creation
  and update dates. Ask about the organisation, one repository or one of its
  environments. For a repository, ask separately for inherited entries to
  see what the organisation shares with it. For an organisation entry, give
  its name to see the selected repositories or its all or private policy.
  Matching dates alone cannot prove which key was stored or when it was used.
- `credential-authorizations`: credentials authorized for SAML single sign-on,
  with who holds each and when it was last used.
- `repositories`: every repository, most recently pushed first, with its
  visibility, default branch, language and last push, and the address to
  clone it.
- `workflow-runs`: one repository's Actions runs, newest first, by status or
  branch; or, without a repository, the latest run on the default branch of
  each of the most recently pushed repositories (20 unless asked for up to
  100), failures first.
- `workflow-run`: one run's jobs, the step each failed job stopped at, and the
  errors and warnings it reported, by file and line.
- `commit-checks`: every check run and commit status on a commit or the
  default branch: GitHub Actions, code scanning and other CI alike, failures
  first.
- **check-access**: see [When something does not work](#when-something-does-not-work).

**Listings are bounded and say so.** Each reads up to ten pages of a hundred
(thirty for Actions variables), unless an agent asks for everything.
Reads that go repository by repository, such as rules, deploy keys and the
latest workflow runs, take
the most recently pushed first and say when there were more.

## The alert watch

Secret scanning concerns credentials exposed in code. Pion asks GitHub to
omit leaked values from alerts, including when checking access. The Actions
inventory covers entries configured for workflows separately.

GitHub Detection checks the organisation's alerts and wakes the agents it is
assigned to for every new leaked secret, and for new code scanning and
Dependabot alerts that are high or critical, naming `security-alerts`.

A feed that cannot be read, such as code scanning on an organisation without it,
does not stop the others. Its agents are woken once to say so, and once more
after Pion restarts if it still cannot be read; one that fails only for a while,
such as while GitHub limits requests, is told after half an hour. Each check
reads a day back, so what a short outage hid is still found.

## When something does not work

GitHub Audit checks repository access on one repository and environment
access on its first environment, if available. An untested environment is
unknown. Ask about the specific repository and environment to confirm access.

Ask an agent to run **check-access**. It says who signed in and whether they
are an owner, how the App is installed on the organisation, which of the
permissions the tool uses the installation lacks, and any it holds beyond
them, then tries each read once and says, for each that fails, what to change:

- **"the GitHub App lacks …"**: add that permission to the App, then approve it
  on the organisation's installation (**Settings › GitHub Apps › Configure**).
  GitHub asks an owner to approve every permission added later.
- **"it needs an organisation owner"**: connect the tool again, signed in as an
  owner.
- **"needs GitHub Enterprise Cloud"**: the organisation's plan does not have it.
- **"enforces SAML single sign-on"**: sign in through the identity provider,
  then connect again.
- **"The App is not installed on the organisation"**: install it, or have an
  owner approve your request. Until it is installed, only public repositories
  are visible, and the other failures in the same check may name a permission
  or role that is not the cause: install the App first, then check again. An App registered under your own account cannot be
  installed on the organisation; see
  [Registering the Apps under the organisation](#registering-the-apps-under-the-organisation).
- **"GitHub did not accept the sign-in"**: it was revoked, unused for six
  months, or the App was suspended or uninstalled. Connect again.

## Containing an incident

Find the target with GitHub Detection or GitHub Audit first, and record it as
evidence. Each
action reads what it acts on first, refuses what is already as asked, and
keeps an **undo record** of what undoing it takes before sending anything; its
result gives the record's ID. `undo-records` lists them. A change is reported
done only when a read afterwards shows it.

Pion refuses to remove, block or demote the person the tool is signed in as,
and the organisation's last owner.

| Action | What happens | Undo |
| --- | --- | --- |
| `remove-member` | Loses every team and repository; their forks of private repositories are deleted; GitHub emails them | `reinstate-member` re-invites them with GitHub's **reinstate** role, which within three months gives back their role, teams, access and forks once they accept; it needs a free seat |
| `remove-outside-collaborator` | Removed from every repository. Pion first records the repositories they reach and their permission on each, reading up to 300 repositories, and says when it read fewer than the organisation has | `restore-collaborator` invites them back to each recorded repository with its permission; they accept each invitation |
| `cancel-invitation` | The invitation can no longer be accepted | Invite them again; the record keeps the role and teams |
| `block-user` | If they are a member or outside collaborator, removes them first, as above, all under one approval; then blocks them. Their invitations are cancelled and their stars, watches and assignments removed | `unblock-user` lifts the block; giving back membership or repository access is a separate step, with the removal's own record. Stars and watches do not come back |
| `demote-owner` | An owner becomes a member | `restore-owner`; GitHub emails them |
| `remove-from-team` | Loses what that team gives them; they stay in the organisation | `restore-team-membership`, with their recorded role |
| `revoke-fine-grained-token` | The token loses access to the organisation; its owner is emailed | **Cannot be undone**: the owner asks for access again |
| `delete-deploy-key` | Whoever holds the private key loses the repository | `restore-deploy-key` adds the same public key back, under a new ID |
| `disable-webhook` | The hook stops delivering; it and its settings are kept | `enable-webhook`; events missed meanwhile are not sent again |
| `revoke-sso-credential` | A token, SSH key or App token loses the organisation (Enterprise Cloud) | **Cannot be undone** by Pion: the person authorizes it again |
| `disable-actions` | No workflows run in one repository, or in the whole organisation | `enable-actions` puts back the recorded settings, and which repositories were allowed |
| `cancel-workflow-run` | A queued or running run stops | **Cannot be undone**; the workflow can be run again as a new run |
| `report-leaked-token` | GitHub revokes the token and tells its owner | **Cannot be undone**: the owner makes a new token |

**Reporting a leaked token** works for any classic or fine-grained personal
access token, OAuth app token, or GitHub App user or refresh token, the
organisation's or not. GitHub accepts these reports only from someone not
signed in, so Pion sends it to `api.github.com` without the tool's sign-in.
Pion never keeps or repeats the token: its record holds only the kind of token
and a short SHA-256 fingerprint. The token is still in the approval request and
the conversation it came from, and Noodle keeps a declined or expired approval
request for 7 days. GitHub takes 60 such reports an hour from one address.

## What GitHub's API cannot do

- **Suspend or uninstall another GitHub App.** Only an owner can, in the
  organisation's **Settings › GitHub Apps**: choose **Configure** on the App,
  then **Suspend** or **Uninstall**. `app-installations` says so beside each.
- **List or revoke classic personal access tokens**, except through SAML
  credential authorizations on Enterprise Cloud.
- **Give a revoked fine-grained token its access back.**
- **List deploy keys across the organisation** at once: they are read
  repository by repository.
- **Read or change which OAuth apps the organisation allows.**
- **Block for a time**: a block made through the API lasts until lifted.

Left out of Containment on purpose: removing self-hosted runners (the machine
must be re-registered, and stays compromised), deleting webhooks (disabling
keeps them), and making repositories private (stars, watchers and forks are
lost for good).

## What to check on a live account

Some of GitHub's behaviour is not stated plainly in its documentation. When
first connecting each tool, check:

- **Renewal.** After eight hours, a read still works without connecting again:
  Pion renews the sign-in with no client secret, as GitHub's documentation
  says the device flow allows.
- **Membership reads.** `GET /orgs/{org}/memberships/{user}`, which
  Containment reads before removing, demoting or blocking, works under
  Members: read; GitHub's permissions page does not list it.
- **Sign-in with no scopes.** GitHub's answer to a GitHub App sign-in lists no
  scopes, and Pion asks for none; the sign-in completes.
- **A webhook's secret.** GitHub's documentation warns that updating a webhook
  may remove its secret. `disable-webhook` and `enable-webhook` send only
  whether the hook is active, then check whether a secret is still set, and
  say so if it was lost.
- **Owner-only fields.** Run `org-settings` and `members-without-2fa` signed in
  as a member and as an owner, to see which fields GitHub hides from a member.
- **Cloning.** A clone of a private repository with GitHub Audit's token, as
  the password of `x-access-token`, works.
- **A failed job's errors.** `workflow-run` reads them as the annotations of the
  check run with the job's ID; check that a failed job's errors appear.
- **Rate limits.** A user sign-in has 5,000 requests an hour; reads that go
  repository by repository use one request per repository, so an organisation
  with thousands of repositories reads only part at a time.
