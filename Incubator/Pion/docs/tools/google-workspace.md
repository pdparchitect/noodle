---
guides: [setup]
---

# Google Workspace

For files, email and events, see [Google Drive, Docs, Gmail and Calendar](#google-drive-docs-gmail-and-calendar).

Pion has three Google Workspace admin tools, each with its own sign-in:

- **Google Workspace Detection** reads your audit reports: sign-ins, admin actions,
  apps granted access, Drive activity and more, and who holds which admin role.
  It wakes the agents it is assigned to when an audit event means an attack. It
  cannot change anything.
- **Google Workspace Audit** reads how the organisation is set up, as evidence
  for a review: its current settings, admins, users, groups, phones and
  domains. It cannot change anything either.
- **Google Workspace Containment** shows an account's state and contains it:
  signing a user out everywhere, resetting a stolen password, removing
  recovery details an attacker set, revoking an app's access, deleting an app
  password, blocking a phone from syncing, and suspending or restoring a
  user. Agents can look at an account
  freely, but every action waits under **Approvals** for the champion, showing
  exactly what it will do and the agent's reason, and runs only once approved.
  The Investigation's Audit Log records each request and how it was decided.

Audit reads the policies its administrator can see. Detection can watch
for attacks without access to those policies. The access
to change accounts is given on purpose, to the agents you choose: an agent
without the containment tool cannot request its actions, and the sign-ins of
the other two never carry access that could change an account.

The quick steps for each are under **Setup Steps** in **Settings → Tools**. This
guide explains them.

The pages they use:

- [Admin SDK API](https://console.cloud.google.com/apis/library/admin.googleapis.com),
  to enable in the Google Cloud project, and for Google Workspace Audit the
  [Cloud Identity API](https://console.cloud.google.com/apis/library/cloudidentity.googleapis.com)
  too. Enable them first: Data Access takes a scope only once its API is
  enabled.
- [Google Auth Platform](https://console.cloud.google.com/auth/overview), its
  [Data Access](https://console.cloud.google.com/auth/scopes) scopes and its
  [Clients](https://console.cloud.google.com/auth/clients).
- The Admin console's [Admin roles](https://admin.google.com/ac/roles) for the
  roles, and [API controls](https://admin.google.com/ac/owl) to mark Pion's client
  Trusted.

## Google Drive, Docs, Gmail and Calendar

To gather evidence for an audit, give the agent **Google Drive** to find and
read files. Add **Google Docs** to work with a document by link or ID.
**Gmail** handles messages, labels and drafts. **Google Calendar** handles
calendars, events and invitations. Each tool has its own sign-in. Connect
only the ones the agent needs.

Use a separate Google Cloud project for these tools. **Setup Steps** shows
which APIs and permissions each tool needs and the bundle ID for your copy of
Pion. You can use the same iOS Client ID for all four tools in that copy.

These tools can make changes. For a review, sign in with an account that has
only **Viewer** access to the evidence and ask the agent to cite the files it
reads. Google's [file eligibility rules](https://developers.google.com/workspace/drive/api/guides/drive-mcp-server-file-eligibility)
can also limit which files the agent can open.

## Projects and accounts

This layout covers Detection, Audit and Containment for Google Workspace and
[Google Cloud](google-cloud.md). Pion signs in to each as a person, through a
client your organisation makes. It uses no service account, key file or
domain-wide delegation, so make none for it.

Use **two Google Cloud projects**. In each project, set the Google Auth Platform
audience to **Internal** and create one iOS client with the bundle ID shown in
Pion’s **Setup Steps**.

| Project | Tools | APIs to enable |
| --- | --- | --- |
| For reading, such as `sec-read` | Google Workspace Detection and Audit, Google Cloud Detection and Audit | Admin SDK, Cloud Identity, Chrome Management for Chrome inventory, Cloud Logging, Cloud Asset, Security Command Center, Cloud Resource Manager, Policy Analyzer, Recommender |
| For acting, such as `sec-respond` | Google Workspace Containment, Google Cloud Containment | Admin SDK, IAM, Cloud Resource Manager, Compute Engine, Cloud Storage |

The projects hold only the APIs and clients, and no resources. Google asks for a
billing account on the second before it enables Compute Engine. Let as few
people as possible change either project, the second above all.

**Five accounts**, used for nothing else:

| Account | Signs in to | Access |
| --- | --- | --- |
| Detection | Google Workspace Detection and Google Cloud Detection | An admin role that only reads, and viewer roles in IAM |
| Workspace Audit | Google Workspace Audit | A delegated admin with read access to the settings under review |
| Cloud Audit | Google Cloud Audit | Viewer roles in IAM |
| Workspace Containment | Google Workspace Containment | The Pion Containment admin role |
| Cloud Containment | Google Cloud Containment | The Pion Containment custom role in IAM |

Keep super admins out of Detection and Containment. A super admin can make itself an
administrator of Google Cloud, and Google Cloud Audit's sign-in can do whatever
its account can, so the two must not be one account. Protect all five with
security keys.

Three things to know before signing in:

- **Signing out reaches further than one tool.** Google ends what an account
  granted to a whole project, not to one client
  ([Google's guide](https://developers.google.com/identity/protocols/oauth2/native-app)).
  Signing out of Google Workspace Detection also signs out Google Cloud
  Detection when both use the same account and project: sign in to the other
  again.
- **Google Cloud session control can end the Google Cloud tools' sign-ins.** If
  your organisation makes people sign in to Google Cloud again every few hours,
  it applies to every app that asks for Google Cloud's access. Mark Pion's
  clients **Trusted** in [API controls](https://admin.google.com/ac/owl), and
  tick **Exempt Trusted apps** under Security › Access and data control ›
  Google Cloud session control
  ([Google's guide](https://knowledge.workspace.google.com/admin/security/set-session-length-for-google-cloud-services)).
  Otherwise the alert watch stops each time, and agents tell you to sign in.
- **Containment's Google Cloud access can be temporary.** With
  [Privileged Access Manager](https://docs.cloud.google.com/iam/docs/pam-overview)
  the Cloud Containment account holds its role only for the hours it needs, once
  someone approves. It covers roles in IAM, not admin roles in the Admin console.

## How Google limits what Pion can do

Two things decide what a Google sign-in can do, and Google checks both on every
request:

- **The access Pion asks for when you sign in.** This is the most Pion can ever
  do with that sign-in.
- **The admin role of the account that signs in.** Anything outside it is
  refused, whatever Pion asked for.

What Pion can do is only what both allow. Google's access for managing users is
broad: the access that lets Pion suspend a user would also let it reset
passwords, change recovery details or make someone an admin, and Google offers
nothing narrower. Pion only ever asks Google for the actions listed in this
guide, but the admin role is what really limits a sign-in, should anything go
wrong. So the setup steps have you sign in with an admin account kept for Pion,
whose role allows only what the tool needs. Different requests can succeed or
fail on the same account. Ask the agent to run **check-access** on each tool.

## Checking an OAuth grant search

While a search runs in the background, ask the agent how many pages and
records it has read so far and when Google last replied. The counts cover
the current call and start again when the next call begins. Google can
return empty pages, so the page count may rise while the record count stays
the same.

With Audit or Detection, ask the agent to show the dates it checked and
whether it finished each of the four reports covering grants, revocations,
domain-wide delegation and its removal. If the agent searched a month at a
time, check all four reports for every month. Retry only the windows with gaps.

For a slow search, ask how many pages and records each report returned, how
long it took and whether Google limited any requests. The time spent waiting
for replies includes network time. A large number of authorisations alone
cannot tell you which app caused a delay or whether it refreshed tokens.
Even a complete history for the dates you chose can miss access granted earlier.

## Managed Chrome and ChromeOS

Audit and Detection can both read Chrome inventory. Enable the
[Chrome Management API](https://console.cloud.google.com/apis/library/chromemanagement.googleapis.com)
in the reading project before adding the scopes in **Setup Steps**. Reconnect
each tool to grant the new scopes. Existing sign-ins can keep reading the
reports they already have access to.

| What to ask the agent for | What to check in the admin role |
| --- | --- |
| Browser versions by platform and channel | View Chrome Versions Report |
| Recent enrolments, inactive browsers and pending updates | View Chrome Insights Report |
| Installed apps and extensions, their permissions and the machines reporting an app ID | View Extensions List Report |
| Managed profiles, user, device, browser version and last policy sync | Settings › Managed Browsers and access to the signed-in user's Directory entry |
| ChromeOS serial numbers, status, OS version, organisational unit and last sync | Access to view ChromeOS devices |

Google lists the [report privileges](https://developers.google.com/chrome/management/guides/reports_api)
under **Services › Chrome Management** or **Services › ChromeOS › Settings**.
Review the [managed profile privilege](https://developers.google.com/chrome/management/guides/profiles_api)
before granting it. If it gives more control than intended, ask the admin
for an export instead.

Keep browser, profile and device counts separate. One machine can have several
profiles. A profile alone does not prove that the browser is enrolled. Each
report depends on what the organisation collects and the admin can see.

Detection watches reported Chrome password breaches and reuse, suspicious
browser launches, unsafe site visits and malware transfers. Review the event
outcome to see whether Google blocked the action. Ask for the Chrome activity
report to review routine extension installations.

## Google Workspace Detection

Detection reads audit reports, users, admin roles, groups, mobile devices,
domains and [Chrome inventory](#managed-chrome-and-chromeos). Agents can
investigate an account in several ways.

- **Its activity**, and what admins did to it, in one timeline across every
  report it appears in: sign-ins, password, recovery and 2-step verification
  changes, app grants, Drive, Gmail, Calendar, Chat, Meet, Keep, Chrome, the
  data protection rules it set off, Looker Studio, Google Cloud, Gemini,
  Takeout and Vault exports, groups and admin actions. The timeline says which reports it
  searched, which it could not read and which held more than it read. A
  deleted account's history is read by its profile ID, which listing deleted
  accounts gives.
- **An address:** everything one IP address did, across every report and
  account, Gmail included for the window's last 30 days.
- **Who it is:** admin roles, 2-step verification and whether it is enforced,
  recovery email and phone (flagged when they lead outside the domain), aliases.
- **What it reaches:** its groups and who else reads them, flagging outside
  members; the phones and tablets that sync its mail and files.
- **OAuth apps:** every app people granted access in the last six months, by
  client ID and scopes, with who granted and revoked it, and what each app
  pulled through its API calls and how much data. Apps an admin gave
  domain-wide delegation, which act as anyone without their consent, are
  listed too, since no one's own app list shows them; the Admin console's
  [Domain-wide delegation](https://admin.google.com/ac/owl/domainwidedelegation)
  page lists every app that holds it now. Everything one app's client ID did
  across Drive, Gmail, Calendar, admin actions and its tokens is listed by the
  account it acted as, and whether it impersonated them. Google cannot ask
  most of these reports for one app, so they are read whole and the result
  says when one held more than was read.
- **Who clicked:** in a phishing case, who clicked a link in mail, in the
  message or in an attachment preview, found by the link's address or domain,
  or by the message's subject. A link copied into a browser is not counted.
- **Where a message went:** for up to 30 days, by its Message-ID, sender,
  recipient or subject: who received it, opened it, replied, forwarded it,
  downloaded its attachments, had it reclassified as spam or deleted it, and
  who likely still holds it. Google does not document which details of a
  Gmail event hold the sender, recipient and subject, so Pion looks for them
  itself; if a message cannot be found one way, try another. A Message-ID
  matches only the message's own ID, whole, and which mailboxes still hold a
  message is said only when each event carries that ID.
- **What left:** files opened, shared, downloaded or made public, and exports
  through Takeout or Vault. For one person or everyone, Drive's downloads,
  copies and prints are counted by person and file; files shared with people
  outside the organisation are grouped by their domain; files made public or
  open to anyone with the link, and files handed to a new owner, are listed,
  each with the file's ID and title so it can be fixed. When the
  organisation's domains cannot be read, every share and new owner is listed,
  said not known to be inside or outside.

It also wakes the agents for the signs of an account being taken over: a
suspicious sign-in, whether Google blocked it or it succeeded; 2-step
verification turned off, recovery details changed, mail forwarded outside the
domain, an email monitor or mail route added, backup codes generated by an admin,
or a mailbox dump requested; and for an app given domain-wide delegation, or
trusted, unblocked or exempted from the domain's app controls; and for an admin
role given to someone, or a privilege added to a role, which widens it for
everyone who holds it. It wakes them too for:

- **An admin taking over someone's account:** a recovery phone set, a security
  key added or taken away, Advanced Protection or security-key-only sign-in
  turned off, a session Google blocked let through, or a password reset and
  its temporary password viewed. Some organisations reset passwords every day,
  so these resets take their turn after sign-ins and takeovers, and agents
  check who reset it and why.
- **A suspicious session let through a sensitive action**, and a passkey
  removed.
- **Domain mail rules:** a Gmail routing, compliance or other mail setting
  added or changed, which can send or copy mail out without any user's
  settings showing it.
- **Defences loosened:** 2-step verification's enforcement or allowed methods
  (not when narrowed to security keys only), less secure apps, API access,
  apps trusted by scope, in bulk or because the domain owns them,
  context-aware access, session length and reauthentication, password
  recovery for users or super admins, a new domain or domain alias, and an
  admin role made or changed.
- **What left:** a Takeout started or scheduled, a Vault export made, a Vault
  retention rule or the default retention changed or deleted, and an admin
  moving an account's data to someone else.
- **An app granted access that reads, sends or forwards mail, reads files,
  runs Apps Script or administers the domain**, as consent phishing asks for. Apps with
  less access, such as a calendar app or signing in with Google, do not wake
  anyone; `oauth-apps` lists them all.
- **A harmful app found on a phone.**
- **A file made public on the web or open to anyone with the link** by a
  user. A file shared with one person outside the organisation does not wake
  anyone, as it is common and telling it apart takes more reading; agents find
  those with Drive's exposure search.

The note can include up to two event IDs. Agents can use them to find specific
events while checking the full time window.

When the same user grants an app the same or less access, Pion skips the repeat
if it can confirm the earlier grant and check for revocations. Wider access
and sensitive grants after a revocation still wake agents. After Pion restarts,
an earlier grant may be outside the six hours it checks, so a repeat can look new.

A check that cannot read one of these for the moment
fails and is tried again from the same point, and each check reads six hours
back, as Google lists a few events late, so nothing is skipped.

The access apps hold *now*, rather than what the audit log recorded, can only be
read with the access that also signs people out, so it is in Google Workspace
Containment.

**Least access** starts with a dedicated delegated admin and a custom role
holding **Reports**, **Users › Read** and **Groups › Read**. Add read access
to admin roles, mobile devices and domains where available. Keep super admins
out of Detection because it stays signed in.
Its Google Cloud project needs the
[Admin SDK API](https://console.cloud.google.com/apis/library/admin.googleapis.com)
enabled.

If a read fails, ask a super admin to review the account under
**Directory › Users › Admin roles and privileges**. Check the inherited roles
and organisational units under **Privileges**. Mobile Device Management and
Domain Management allow changes. Leave them off when the review needs only
evidence and ask the admin for any missing records.

## Google Workspace Audit

Audit adds read access to current settings through Cloud Identity and to
organisational units through the Directory. Ask for the visible unit paths
and IDs to check which groups of users are covered, even if the account
cannot read the policies themselves.

- **The organisation's current settings:** whether 2-step verification is
  enforced and with which methods, less secure apps, how long web sessions
  last, the password policy, account recovery, who Drive files can be shared
  with outside the organisation and how new files are shared by default,
  automatic mail forwarding, Chat and Meet with people outside, and which apps
  may reach the organisation's data, each for the organisational unit or group
  it applies to, said plainly; every other setting Google gives is listed as
  it gives it. Agents can ask for one organisational unit by its path, such as
  `/Engineering`. Google lists only settings with a value set, so agents say
  which of these it did not list.
- **Who administers it:** the super admins and every admin role, with what it
  allows and who holds it.
- **Its accounts:** who lacks 2-step verification, who is suspended and when each
  last signed in; and for a sampled user, their groups and phones.
- **Every phone and tablet in the domain:** who owns each, its model, OS and
  status, when it first and last synced, and whether Google finds it
  compromised, with counts of those approved but not synced for 90 days or
  more, blocked, pending and compromised. Approved ones come first, longest
  unsynced first: a
  phone sold, lost or replaced stops syncing but stays approved until an admin
  removes it. Agents can ask for one person's, one status, or only those not
  synced for a number of days. Google does not say whether a device is
  personal or company-owned; its type says how it syncs, and for Android
  whether the account is in a work profile.
- **The domains:** every domain and alias the organisation has, which is
  primary and which are not verified. Whether others can send mail as them
  (SPF, DKIM, DMARC) is public, and Pion's DNS tool checks it with no setup.
- **Apps and sharing:** the apps people granted access and those given
  domain-wide delegation, and files shared outside or made public, as far back
  as Google's audit events go.
- **Evidence of change:** who changed a setting or a role, and when, from the
  admin events.

**Who signs in.** Start with a delegated admin who has **Reports**, **Users › Read**,
**Groups › Read**, **Organizational Units › Read** and read access to the
policies being reviewed. Google [limits delegated administrators to policies
they can see](https://docs.cloud.google.com/identity/docs/how-to/list-get-policies#list_policies_as_a_delegated_administrator).
A missing setting may be outside the account's access, unset or unavailable
in the edition. Ask a super admin for the relevant Admin console pages before
drawing a conclusion about a missing setting.

Its Google Cloud project needs the
[Admin SDK API](https://console.cloud.google.com/apis/library/admin.googleapis.com)
and the [Cloud Identity API](https://console.cloud.google.com/apis/library/cloudidentity.googleapis.com)
enabled.

Chrome and ChromeOS reports do not cover every laptop or desktop.
The mobile audit report's events also cover laptops and desktops
enrolled through endpoint verification, as device types `DESKTOP_CHROME`,
`MAC`, `WINDOWS` and `LINUX`. The apps that hold access to accounts now and
users' app passwords are read with Google Workspace Containment, as Google gives
them only to access that could also end them.

## Google Workspace Containment

Pion asks for Google's access to manage users, which suspending, resetting a
password and removing recovery details take; for its access to manage users'
security, which signing out, apps and app passwords take; and for its access to
act on mobile devices.

**Least access:** an admin account kept for Pion, with a custom role holding
only:

- **Users › Read**, to see an account's state
- **Users › Update › Suspend users**, **Reset password** and **Force password
  change**, and nothing else under Update
- **Security › User Security Management**, for sessions, apps and app passwords
- **Services › Mobile Device Management**, to list a user's phones and tablets
  and block one

To let agents remove a recovery email or phone too, add **Users › Update**
itself. Google names no narrower privilege for recovery details, and Update
lets the role change any non-admin's profile, so leave it out if you would
rather remove recovery details yourself; the other actions work without it.

With this role a lost sign-in could suspend users, end their sessions, reset
their passwords and block their phones, but could not make anyone an admin or
act on an admin. Only a super admin can reset another admin's password.

The access to act on mobile devices is the narrowest Google offers that both
lists them and acts on them.

What each action does:

| Action | Effect | Undo |
| --- | --- | --- |
| Sign out | Ends every web and device session; the user must sign in again. | Nothing to undo. |
| Reset password | Replaces the password with a random one nobody knows, Pion included, to be changed at the next sign-in. Sessions already open keep working, so agents sign the user out too. | An admin sets the user a new password in the Admin console, or the user recovers the account. |
| Remove recovery details | Clears the recovery email, phone or both; the result says what they were. | The user adds their own again in their Google Account. |
| Revoke an app's access | Removes every token the user granted that app. | The user grants it again. |
| Delete an app password | That password stops working. | The user makes a new one. |
| End backup codes | The user's backup codes for 2-step verification stop working. | The user makes new ones. |
| Block a phone | The phone or tablet stops syncing the account; what it holds stays. | Unblock it on the Admin console's [Devices](https://admin.google.com/ac/devices) page. |
| Suspend | The user cannot sign in or use any service. | Restore them. |
| Restore | Lifts a suspension. | Suspend again. |

Signing out alone does not lock an attacker out: a stolen password, an app the
attacker was granted, or an app password still works. To contain an account
that may be in someone else's hands, suspend it, or sign it out and also reset
its password, remove recovery details the attacker set, revoke the apps and app
passwords that should not be there, end the backup codes, and block a phone the
attacker added.

Pion never wipes the account from a phone. Google's account wipe leaves
personal data only on a personal device: it resets company-owned and work-only
Android phones and supervised iPhones to factory settings, personal data and
all ([Google's guide](https://knowledge.workspace.google.com/admin/devices/wipe-corporate-data-from-a-device)),
and Google's Directory cannot say how a phone is owned or managed. Agents block
the phone and recommend that you wipe the account in the Admin console's
[Devices](https://admin.google.com/ac/devices) page once you have confirmed how
it is owned and managed there.

Agents list the account's apps and app passwords before suspending it, as the
record of what it had granted. Restoring an account is not simply undoing: reset
its password and check its recovery details, 2-step verification and apps first.

## Caveats

- **Admins cannot be contained with the least-access role.** User Security
  Management only covers users who are not admins, and only a super admin can
  reset another admin's password, so signing out, revoking apps or resetting
  the password of an admin is refused. Contain a compromised admin yourself, in the
  Admin console.
- **User Security Management can also turn off 2-step verification** for users
  who are not admins. Pion never asks for that, but a lost sign-in with this
  role could. Keep the Pion admin account's own sign-in protected.
- **The consent screen looks alarming.** Google describes the containment access
  as seeing, adding, editing and deleting users. That is the broad access
  described above; the admin role is what narrows it.
- **Your organisation may block the sign-in.** If it limits which apps may reach
  Google's APIs, mark Pion's client as **Trusted** in the Admin console's
  [API controls](https://admin.google.com/ac/owl).
- **Containment has a project and client of its own.** Google's access for
  changing accounts is then never on offer to the tools that only read; see
  [Projects and accounts](#projects-and-accounts).

## Optional temporary credentials

Each Workspace tool offers `temporary-credentials`. With your sidebar
approval, Pion obtains a fresh access token for the connected Google admin
and saves it privately for direct API calls. Its granted permissions and the
admin's Workspace roles remain the access limits.

This uses the existing renewable sign-in and needs no extra token-creation
permission. Direct scripts do not inherit Pion's operation list or request
checks. Keep each tool's dedicated admin and app permissions minimal; decline
the request to keep the investigation within the adapter. There is no separate
Pion switch for this handoff, and it does not create a command-line login profile.

## When something does not work

Ask an agent to run **check-access**. Audit and Detection check the verified
email and admin status when available, then try individual reads. A successful
request can still return only part of the organisation. If Google reports a
missing scope, add it under **Data Access** and reconnect. If an API is disabled,
enable it in the reading project. If only one request returns HTTP 401, check
the scope and role for that request before assuming the sign-in expired.

Google Workspace Containment tries reading users, one
non-admin's sessions and the mobile devices; it does not try suspending,
resetting a password, removing recovery details or acting on a phone, as those
change an account, and says instead what each needs.

## Reading results

- **Results say when they are incomplete.** Every search reads page after page,
  and says when there was more than it read or when a report or account could
  not be read. What one report found is kept when another is refused. When the
  alert watch cannot read a report, it wakes the agents once to say so, and
  once more after Pion restarts if it still cannot.
- **The alert watch keeps at most 500 events a check.** When there are more,
  each watched event takes its turn, so a burst of one, such as a rule firing
  hundreds of times, cannot push out a suspicious sign-in. One watched event
  with more than its share in a check can still lose its oldest events there;
  the wake then says there may be more, and `security-events` reads them.
  Where the watch keeps only some of an event's records, such as apps granted
  access to mail but not a calendar app, it reads on further back in the
  window; if there are still more than it can read, it wakes the agents once
  to say so rather than staying silent.
- **Silence is not proof.** Google lists events minutes to hours after they
  happen and keeps most for 180 days. Gmail events can be read only for windows
  of 30 days at most, so a longer timeline reads Gmail for its last 30 days.
- **What these tools cannot see:** current mail forwarding addresses, filters
  and delegates, a complete laptop and desktop inventory, and Google's own Alert Center.
  Google shows mail settings and the Alert Center only to a service account
  with domain-wide delegation, which Pion does not use. The mobile report's
  events do include laptops and desktops enrolled through endpoint
  verification. Connect Proofpoint or Microsoft Defender for mail, and
  CrowdStrike or Defender for endpoints.
- **Google Workspace Audit shows the current settings its account can read.**
  Detection sees a setting only when someone changes it, in the
  admin events. Without Audit, agents ask you for the Admin console page when
  a setting matters.
- **Containment cannot act on admins.** User Security Management never covers
  admins, and only a super admin can act on a super admin, so agents hand a
  compromised admin to a super admin with exactly what to do in the Admin
  console.
- **Revoking tokens does not undo domain-wide delegation.** An app an admin
  gave it keeps acting as anyone until an admin removes it on the
  [Domain-wide delegation](https://admin.google.com/ac/owl/domainwidedelegation)
  page.

