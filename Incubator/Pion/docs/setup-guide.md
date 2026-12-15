---
guides: [setup]
order: 0
---

# Setting up Pion

This guide is for the administrators who prepare the accounts and access that
Pion's tools use. Pion reaches your services only through the tools you connect
in **Settings → Tools**, each with an account, app or key of its own.

## What to prepare

- A harness account for each person using Pion: Codex, Claude Code, or Apple
  Intelligence on the Mac itself.
- For each service the team should use, the account, app or key its tool asks
  for. Every tool's own steps are under **Setup Steps** on its form in
  **Settings → Tools**; the chapters that follow explain the services that need
  the most setting up.

## Good practice

- Give every tool an account of its own, used for nothing else, so its activity
  stands out in the service's own logs and you can revoke it without breaking
  anything else.
- Keep a service's detection, audit and containment tools apart: their ordinary
  operations use the watching, reviewing or response access that each needs.
- For Google, make the projects and accounts in **Google Workspace**'s
  [Projects and accounts](tools/google-workspace.md#projects-and-accounts) first:
  all six Google tools use them.
- Give each tool the least access its Setup Steps list, and no more.
- Protect the accounts that sign in as administrators with the strongest
  sign-in the service offers.
- Revoke a tool's account or key when it is no longer used, or when the Mac
  running Pion changes hands.

## Optional temporary credentials

Agents can ask for temporary credentials when a tool's usual operations fail
or do not cover the investigation. You approve or decline each request in the
sidebar. This applies to detection, audit and containment tools alike; outside
the adapter, the issued credentials have the access the provider grants them.

Supported sign-ins can obtain fresh expiring access through AWS IAM Identity
Center, a renewable browser sign-in, or an app's client ID and secret. This
includes the corresponding AWS, Google and Microsoft cloud tools and other
services using those sign-ins. A sign-in without a renewable grant cannot use
that route. Pion does not hand agents the saved refresh token or app secret.
The expiry follows the provider's session or access-token lifetime.

Decide separately for each connected account whether to approve access outside
Pion's adapter. A script or provider command-line tool can use the issued
credentials for anything their provider permissions allow; the adapter's
operation list, resource selectors and request safeguards do not constrain
those direct calls. Issuance is approved once; subsequent direct calls do not
return to Pion's approval queue.

Some services require an extra permission to create another token. Leave that
permission out unless you want this fallback, as described in each service's
chapter. AWS Identity Center and renewable sign-ins already obtain temporary
credentials for ordinary tool use: there is no separate Pion setting or extra
minting permission that disables only their credential handoff. To keep access
through the adapter, decline those requests; ordinary tools remain available.

Grafana, Splunk and Vercel also support creating expiring tokens with an existing
token. Their service chapters explain the optional permissions. Token creation
defaults to one hour and can request up to six hours. Keep the usual least-access
setup unless you want this fallback; a provider's refusal to issue credentials
does not prevent the tool's ordinary operations from working when their own
authentication and permissions are valid.
