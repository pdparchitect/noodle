---
guides: [setup]
---

# Vanta

The **Vanta** tool reads a compliance program as Vanta keeps it: each
framework's progress and its controls' owners, the automated tests that fail
and the resources that fail them, people's security training, policy
acceptance, background checks and device monitoring, policies and when they
were approved, evidence documents, and vendors with their risk and security
reviews. Agents use it for evidence of SOC 2 readiness (CC1.1, CC1.4, CC4.1,
CC4.2, CC5.3, CC9.2) and ISO 27001 (5.2, 7.3, A.5.19, A.5.22, A.6.1, A.6.3),
and for what to fix first. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Vanta limits what Pion can do

Pion reaches Vanta through a **Manage Vanta application**: a client ID and
client secret made in Vanta's **Developer Console**. It keeps them in this
Mac's Keychain, sends them only to `https://api.vanta.com/oauth/token` to get
an access token that lasts an hour, and sends only that token, as
`Authorization: Bearer …`, with each read to `https://api.vanta.com/v1`.

Vanta does not give an application a role. What a token may do is the scope
asked for when it is issued, and Pion asks for one:

| Scope | Why |
| --- | --- |
| `vanta-api.all:read` | Needed. Reads frameworks, controls, tests and the resources failing them, people and their tasks, policies, documents, vendors and the organisation's name. It changes nothing. |

Pion never asks for `vanta-api.all:write` or any other scope, so its token
cannot change Vanta even though the application itself could be used to.
Vanta has narrower read scopes only for documents, vendors and issues; people,
tests, policies and frameworks need `vanta-api.all:read`.

**Keep the application for Pion alone.** Vanta allows one token per
application at a time: when another script or tool gets a token with the same
client ID, Pion's stops working, and Pion's next token stops theirs.

**To revoke Pion's access**, open the application in the Developer Console
and rotate its client secret, or delete the application.

## Optional temporary credentials

Vanta offers `temporary-credentials`. With your sidebar approval, Pion gets a
fresh access token with the application's client ID and secret and saves it
privately for direct API calls. The client ID and secret stay in Pion. The
token lasts an hour.

Direct calls are not limited to what Pion's tools read: `vanta-api.all:read`
lets them read every part of the Manage Vanta API, including the Trust Center,
risk scenarios, integrations and users. And because Vanta keeps one token per
application, the token handed out is Pion's own. Getting it signs out the
token Pion was using, and Pion's next token, from its next read, signs out the
one handed out. Decline the request to keep access through the tools alone.

## Setting it up

1. **Open the Developer Console.** As a Vanta Admin, open
   [Settings › Developer Console](https://app.vanta.com/settings/developer-console).
   For a tenant in Europe or Australia, use the same path on `app.eu.vanta.com`
   or `app.aus.vanta.com`. Choose **Create**.
2. **Make the application.** Choose the app type **Manage Vanta**, name it
   Pion, and save.
3. **Make the secret.** Choose **Generate client secret** and copy the
   **Client ID** and **Client Secret**.
4. **Add the tool** with both.

Then ask an agent to run **check-access**.

## What agents can do

- `frameworks` shows each framework in the program, such as SOC 2 or ISO
  27001, with how many controls are complete and how many documents and tests
  pass. Give a framework's ID as it lists them, such as `soc2` or
  `iso27001_2022`, to list its controls, those without an owner first.
- `failing-tests` lists the automated tests that need attention, the soonest
  remediation deadline first, with their category, integration, owner and how
  many items fail, and the resources failing the first ten, such as an AWS
  account, a bucket or a person. Give a framework's ID to keep to its tests;
  an ID the program does not have is answered with the IDs it does.
- `people` counts current staff, or another employment status, by the state of
  each security task: training, policy acceptance, background check, device
  monitoring and custom tasks. It lists who is overdue or due soon, with the
  trainings and policies each still owes.
- `policies` lists each policy with its status and when it was last approved,
  and flags those never approved, approved more than a year ago (or as long as
  asked), expired, or needing remediation.
- `documents` counts the evidence documents by status and lists those that
  need a document or an update, for one framework if asked.
- `vendors` counts vendors by inherent risk and flags security reviews that
  are overdue, critical and high-risk vendors never reviewed, and vendors with
  no security owner or risk score.
- `check-access` tries each read once; see below.

Vanta's view is only as good as its integrations and what people upload.
Confirm a sampled item in the system it comes from before relying on it.

## When something does not work

Ask an agent to run **check-access**. It names the Vanta organisation the
application belongs to, reads one item of each kind the tools read, and says
whether each works and, if not, what to change.

- **"did not accept the application's token"**: the secret is wrong or was
  rotated, the application was deleted, or another program got a token with
  the same application. Give Pion an application of its own, generate a new
  secret, and enter both again.
- **"accepted the token but refused this read"**: Pion's token covers every
  read the tools make, so check that this part of Vanta, such as vendor risk
  management, is in the organisation's plan and turned on. If it is, ask
  Vanta's support why the application may not read it.
- **Vanta will not issue a token at all**: the client ID or secret is wrong or
  was rotated (Vanta's reason is `invalid_client`), or the application is a
  Build Integrations or Auditor one, which cannot be given
  `vanta-api.all:read` (`invalid_scope`). Make a **Manage Vanta** application
  and enter its client ID and secret again.
- **"limiting requests"**: Vanta allows 50 reads a minute for each
  application. Wait a minute.

## Caveats

- Each read is bounded: up to 1,000 people, 500 tests, documents, vendors and
  controls, and 300 policies. A larger population is counted from what was
  read, and the result says so.
- Failing resources are read only for the first ten tests listed.
- Vanta Gov, at `api.vanta-gov.com`, is not supported.

## What to check on a live account

These follow Vanta's API reference, but were tested only against stand-ins:

- that a framework's ID in `frameworks`, such as `soc2`, is the one Vanta's
  test and document filters take.
