---
guides: [setup]
---

# Drata

The **Drata** tool reads what a Drata account keeps as compliance evidence: a
workspace's controls with whether each is ready and who owns it, the automated
monitoring tests that are failing, the evidence library with its renewal
dates, the personnel with their compliance checks, and the vendors and risks
the account tracks. Agents use it to gather evidence for an audit, such as
SOC 2's monitoring, competence, risk assessment and vendor criteria or ISO
27001's control ownership, awareness training, risk treatment and supplier
controls, and to find the gaps before an auditor does. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Drata limits what Pion can do

Pion reads through Drata's public API, version 2, with an **API key**. It keeps
the key in this Mac's Keychain and sends it as `Authorization: Bearer …`, only
to the API host of the region you choose:

| Region | Host |
| --- | --- |
| North America | `public-api.drata.com` |
| Europe | `public-api.eu.drata.com` |
| Asia Pacific | `public-api.apac.drata.com` |

A key works only in its own account's region. To revoke it, delete it in
**Settings › API Keys**; Drata cannot undo that. A key also stops working on
its expiration date.

The key's **Access** decides what Pion reads. Make it **Custom** and give
**Read** on only these permissions:

| Permission | Why |
| --- | --- |
| **Workspaces › List Workspaces** | Finds the account's primary workspace, which the control, test and evidence reads use unless an agent names another. |
| **Controls › List Controls** | Reads controls with their readiness, owners and frameworks. |
| **Monitoring › List Monitors** | Reads the automated tests and their latest results. |
| **Evidence Library › List Evidence** | Reads evidence items, their status and renewal dates. |
| **Personnel & Users › List Personnel** | Reads personnel with their compliance checks. |
| **Vendors › List Vendors** | Reads vendors, their risk and review status. Needs Drata's Third Party Risk Management (TPRM Standard, Third Party Risk Management Pro or TPRM Pro Max). |
| **Risk Management › List Risks** | Reads the risk register. |

Leave out any you do not want read, such as vendors on an account without
Third Party Risk Management: the other tools still work. Don't choose **All
read**, which reaches every current and future read, such as policies, devices
and audit requests, or **All read and write**, which can change Drata. Pion
never changes anything, and Drata does not tell a key which permissions it
holds, so check-access cannot warn you when it holds too many.

**Allowed IP Addresses.** If this Mac reaches the internet from fixed
addresses, list them on the key, so it works from nowhere else.

**Limits.** Drata allows 500 requests a minute from each address. Each tool
call sends one or two requests.

## Setting it up

1. **Create the key.** Signed in to Drata as an administrator, open your
   account menu at the bottom left, then **Settings › API Keys**, at
   `https://app.drata.com/account-settings/api-keys`, and choose **Create API
   Key**. Name it Pion, choose an **Expiration date**, and add **Allowed IP
   Addresses** if you can.
2. **Give it only Read.** Set **Access** to **Custom** and give **Read** on the
   permissions in the table above.
3. **Copy the key.** Drata shows it only once.
4. **Add the tool** with the key, and choose the account's region.

Then ask an agent to run **check-access**.

## What agents can do

- `controls` lists a workspace's controls, with how many are ready, without an
  owner and without evidence, and names each control that is not ready or has
  no owner, with its owners and frameworks. It can keep to one framework, such
  as SOC 2, ISO 27001 or Cyber Essentials, or to controls that are not ready.
- `monitoring-tests` lists the tests whose latest result is failed, or errored,
  passed or any if asked, with when each started failing, when it last passed
  and the controls it tests.
- `evidence` lists the evidence items that need an artifact, have expired, are
  expiring soon or have a failing test, or every item if asked, with their
  renewal dates, schedules, owners and controls.
- `personnel` lists current employees and contractors, or former ones, or
  everyone, counts each failing compliance check, such as security training,
  accepted policies, MFA, background check or a device check, and names who
  fails which. For former staff it shows when they left and their offboarding.
- `vendors` lists the vendors in use, highest risk first, with criticality,
  impact, whether they hold personal data or are sub-processors, renewal dates
  and owners, and can keep to vendors whose review is overdue or due soon.
- `risks` lists the risk register, highest residual score first, with each
  risk's treatment, scores, owners, controls and target date, and names the
  untreated risks and treatments past their date.
- `check-access` tries each read once; see below.

Control, test and evidence reads use the account's primary workspace unless an
agent gives another workspace's ID, which check-access lists. If Drata marks
no workspace as primary and there are several, agents must give the ID. Each list shows
up to 100 records at a time, or as many as 500 if asked, says how many Drata
counted where it does, and gives a cursor for the next page, so an agent can
record the whole population.

## When something does not work

Ask an agent to run **check-access**. It lists the workspaces, then reads one
record of each list the tools read, and says for each whether that works and,
if not, which permission to give.

- **"did not accept the key"**: it is wrong, expired or revoked, the region is
  not the account's, or the request came from an address the key does not
  allow. Check the region, or create a new key.
- **"the key lacks"**: give the key **Read** on the permission it names.
- **"plan does not include"**: the account lacks Third Party Risk Management,
  which vendors need. Ask Drata's account manager to add it, or leave vendors
  out.
- **"terms and conditions"**: an administrator must accept Drata's API terms
  before any key works.
- **"500 requests a minute"**: wait a minute before trying again.

## Caveats

- **Drata's status is Drata's view.** A control marked ready, or a check
  marked passing, is what Drata concluded from its own tests and connections;
  an auditor may still sample the underlying record.
- **A framework filter applies to the page read.** When a workspace has more
  controls than one page holds, an agent reads every page to count a
  framework's controls in full.
- **Owners are capped.** Drata gives up to ten owners of a control, evidence
  item or risk, and says how many more there are.

## What to check on a live account

These follow Drata's API reference, but were tested only against stand-ins:

- that the permission names in the key's **Custom** access read as in the
  table above;
- that a vendor's owner comes with the vendor, which Drata's reference names
  inconsistently.
