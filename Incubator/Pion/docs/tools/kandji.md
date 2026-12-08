---
guides: [setup]
---

# Kandji

The **Kandji** tool reads the Macs, iPhones, iPads and other devices that
Kandji manages: their operating system versions, when they last checked in,
FileVault, their Blueprints and owners, how each Blueprint's Library Items
fare on them, who administers the tenant and what those admins changed.
Agents use it for evidence that endpoints are managed, encrypted and
patched, and that the device management system's own changes are tracked,
as SOC 2 (CC6.1, CC6.3, CC6.8, CC7.1, CC8.1), ISO 27001 (A.5.9, A.8.1, A.8.9,
A.8.15) and Cyber Essentials (secure configuration, security update
management) ask. It only reads.

**Kandji is now Iru.** Kandji's device management is called **Iru Endpoint**,
signed in to from [Iru's sign-in page](https://www.iru.com/login/). Its API,
and so this tool, still answers at the Kandji address shown in Access.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Kandji limits what Pion can do

Pion reaches your tenant at its API address, such as
`kestrel.api.kandji.io`, with an **API token** made under **Account Menu
Button › Access › API tokens**. It keeps the token in this Mac's Keychain and
sends it only to that address, as `Authorization: Bearer …`, with each read.

A token reaches only the API permissions ticked for it, so they are what
limit Pion. Give Pion a token of its own with only these, in whichever
section of the list they appear:

| Permission | Why |
| --- | --- |
| **Device list** | Needed. Lists devices with their platform, OS version, last check-in, MDM, Blueprint, owner, missing and Lost Mode state, and which Macs have FileVault on or off. |
| **Device details** | One device's enrolment, FileVault and recovery key escrow, local accounts and installed profiles. |
| **Device Library Items** | The status of each Library Item on one device. |
| **Device Parameters** | The status of each Parameter on one Mac; only Macs have them. |
| **List Blueprints** | The Blueprints and how many devices each has. |
| **List Library Items** | The Library Items each Blueprint assigns. |
| **Get Library Item Statuses** | How each Library Item fares on every device it is assigned to. |
| **List audit events** | The tenant's audit log. |
| **List tenant admins** | Who administers the tenant, and their names in the audit log. |

Leave every other permission clear: above all device actions such as lock,
erase or Lost Mode, device secrets such as FileVault recovery keys and
bypass codes, and anything that creates, updates or deletes. Pion reads
whether a recovery key is escrowed, never the key. Kandji does not tell a
token which permissions it holds, so check-access cannot warn about extra
ones: check them yourself under the token's **Edit**.

**A token belongs to the admin who made it.** Deleting that admin deletes
their tokens too, and Pion stops working; suspending them does not. Make
the token as an admin who will stay.

**To revoke Pion's access**, open **Access › API tokens**, choose the
token's **⋯ › Revoke**, and enter its name. Revoking also deletes the
token's activity history; to keep it, open the token, choose **Edit** and
untick every permission instead.

## Setting it up

1. **Open Access.** Sign in from
   [Iru's sign-in page](https://www.iru.com/login/), select the **Account
   Menu Button** at the bottom of the sidebar, then **Access**, and the
   **API tokens** tab, as
   [Iru's guide](https://docs.iru.com/en/endpoint/api/iru-api-overview#generate-an-api-token)
   shows. Note **Your organization's API URL**, such as
   `kestrel.api.kandji.io`.
2. **Make the token.** Choose **Add Token**, name it Pion read-only, leave
   **Enable MCP** off, and choose **Create**. Copy the token: it is shown
   only once.
3. **Give it its permissions.** Choose **Next**, then **Configure**, tick
   only the permissions above, and save.
4. **Add the tool** with the token. For the subdomain, give the part of the
   API URL before `.api.`, `kestrel` in `kestrel.api.kandji.io`, and choose
   the API address it ends with: `api.kandji.io` in the United States,
   `api.eu.kandji.io` in the European Union, or `api.iru.com`.

Then ask an agent to run **check-access**.

## What agents can do

- `devices` counts every device, or those of one platform: how many have
  MDM enabled, how many Macs have FileVault off or have not reported it,
  how many have not checked
  in for 30 days (or as many as asked), are marked missing, are in Lost
  Mode or have no assigned user, and how many are on each OS version and
  Blueprint. Give a platform and the oldest version your policy allows,
  such as Mac and 15.6, to count the devices below it. Devices needing
  attention are listed first, with their serial numbers and owners.
- `device` reads one device by serial number or name, for a device an
  auditor sampled: its owner, Blueprint, enrolment, FileVault and whether
  its recovery key is escrowed, local accounts with administrators marked,
  installed profiles, and each Library Item and, on a Mac, each Parameter,
  failures first.
- `compliance` counts, for each Library Item of every Blueprint or of the
  Blueprints named, how many devices pass, fail, are pending or are out of
  scope, and names the devices failing any, with what the last audit said.
  Devices still downloading, installing or applying an item count as
  pending.
- `admins` lists who administers the tenant, with their role, whether they
  are active and when they were added, for an access review.
- `activity` reads the audit log for the last 7 days (up to 90): changes to
  Blueprints, Library Items and API tokens, views of sensitive data such as
  FileVault keys, and device enrolments and removals, with who did each.
  Changes to admins are not in it.
- `check-access` tries each read once; see below.

A device Kandji does not list is unmanaged as far as it knows: compare the
counts with your asset register.

## When something does not work

Ask an agent to run **check-access**. It tries each permission once, on the
first device, Blueprint and Library Item it finds, and says whether each
works and, if not, what to change.

- **"did not accept the token"**: the token is wrong or revoked, or the admin
  who made it was deleted. Make a new one and enter it again. Kandji may
  answer this way for a single missing permission too: when only some reads
  fail, tick the permission named for them.
- **"tick … for it"**: the token lacks that permission. Open it under
  **Access › API tokens**, choose **Edit** and tick it.
- **"could not reach Kandji"** or **"does not know this address"**: check
  the subdomain and API address against **Your organization's API URL**.
- **"used its 10,000 API requests for this hour"**: every token of the
  tenant shares that limit, including other integrations'. Wait an hour.

## Caveats

- `devices` reads at most 3,000 devices. A larger fleet is counted from the
  first 3,000, and the result says so.
- `compliance` reads at most 20 Blueprints, 50 Library Items and 1,200
  devices for each item, and says when it stopped short: name a Blueprint
  to narrow it. One run can make a few hundred requests of the tenant's
  10,000 an hour.
- FileVault in `devices` is what Kandji last collected from each Mac: a Mac
  out of touch for weeks shows the state it had then. A Mac that has not
  reported its FileVault state is counted as not reported, never as
  encrypted.
- Kandji's audit log leaves out changes to admins; they are in Iru's
  **Identity** activity log. For admins, use `admins`, with the date each
  was added, and that log; an empty `activity` is no evidence that admins
  did not change.
- The minimum version applies to one platform at a time, as each has
  versions of its own.

## What to check on a live account

These follow Iru's API reference, but were tested only against stand-ins:

- the exact names of the **Device Parameters**, **List Library Items**,
  **Get Library Item Statuses**, **List audit events** and **List tenant
  admins** permissions in the token's permission list, which Iru's guides do
  not spell out, and the sections each permission sits in (Iru's guides
  name **Device Information** and **Blueprints Management**, but not the
  rest);
- the address the tenant's own console is signed in to;
- that a device's serial number lookup lists devices as the device list
  does, and that a device with no one assigned gives an empty user;
- that tenants given an `api.iru.com` address answer there as at
  `api.kandji.io`.
