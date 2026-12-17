---
guides: [setup]
---

# Kandji

Pion has three Kandji tools, each added with an API token of its own:

- **Kandji Detection** looks for what should not be on your Macs: what starts
  by itself, apps, system extensions, app permissions and local accounts
  across the whole fleet, with what is odd, new or on one Mac only first, and
  what Iru EDR and Vulnerability Management found if you have them. It wakes
  the agents it is assigned to when something needs looking at. It only reads.
- **Kandji Audit** reads how devices and the tenant are set up: operating
  system versions, FileVault, macOS's own protections, how each Blueprint's
  Library Items fare, who administers the tenant and what they changed. Agents
  use it for evidence that endpoints are managed, encrypted and patched, as
  SOC 2 (CC6.1, CC6.3, CC6.8, CC7.1, CC8.1), ISO 27001 (A.5.9, A.8.1, A.8.9,
  A.8.15) and Cyber Essentials (secure configuration, security update
  management) ask. It only reads.
- **Kandji Containment** locks or shuts down a device, puts an iPhone or iPad
  in Lost Mode or takes it out, and turns a Mac's Remote Management off or on.
  Every one of these waits for your approval.

**Kandji is now Iru.** Kandji's device management is called **Iru Endpoint**,
signed in to from [Iru's sign-in page](https://www.iru.com/login/). Its API,
and so these tools, still answers at the Kandji address shown in Access.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Kandji limits what Pion can do

Pion reaches your tenant at its API address, such as
`kestrel.api.kandji.io`, with an **API token** made under **Account Menu
Button › Access › API tokens**. It keeps each token in this Mac's Keychain and
sends it only to that address.

A token reaches only the API permissions ticked for it, so they are what
limit Pion. Give each tool a token of its own with only its permissions, in
whichever section of the list they appear:

| Permission | Why | Detection | Audit | Containment |
| --- | --- | --- | --- | --- |
| **Device list** | Needed. Finds devices, with their platform, OS version, last check-in, FileVault, Blueprint and owner. | Yes | Yes | Yes |
| **Device details** | One device's enrolment, recovery key escrow, local accounts and profiles. | Yes | Yes | Yes |
| **Device Library Items**, **Device Parameters** | The status of each on one device; only Macs have Parameters. | Yes | Yes | Yes |
| **Launch Agents and Daemons** | What starts by itself on each Mac. | Yes | Yes | No |
| **Applications**, **System Extensions** | The apps and system extensions on each Mac. | Yes | Yes | No |
| **Transparency database**, **Local users** | App permissions and local accounts on each Mac. | Yes | Yes | No |
| **Startup settings**, **Gatekeeper and XProtect**, **Application firewall** | Whether macOS's own protections are on, and each Mac's XProtect version. | No | Yes | No |
| **FileVault**, **Activation lock**, **Desktop and Screensaver**, **Certificates**, **Installed profiles**, **Kernel Extensions**, **Device information** | What `fleet-records` reads for an audit. Leave out any you do not want read. | No | Yes | No |
| **Get Threat Details**, **Get Behavioral Detections** | What Iru EDR found. Skip them without it. | Yes | No | No |
| **List Vulnerabilities**, **List Affected Devices** | What Iru Vulnerability Management found. Skip them without it. | Yes | Yes | No |
| **List Blueprints**, **List Library Items**, **Get Library Item Statuses** | How each Blueprint's Library Items fare on its devices. | No | Yes | No |
| **List audit events**, **List tenant admins** | The tenant's audit log, and who its admins are. | Yes | Yes | No |
| **Get Device Commands** | Whether a device has carried out a command. | No | No | Yes |
| **Lock Device**, **Shutdown**, **Enable Lost Mode**, **Disable Lost Mode**, **Remote Desktop** | The commands themselves. Leave out any you never want sent. | No | No | Yes |

Iru lists the permissions for what is on the Macs twice, from **Launch Agents
and Daemons** to **Device information** in this table: under **Prism**, and
under **v2 APIs (Preview) › Prism Categories**. Tick either; Pion uses
whichever the token has. The **FileVault** category reports encryption and
key escrow status. Leave access to the recovery keys themselves off.

Leave every other permission clear: above all erasing a device, device secrets
such as FileVault recovery keys and unlock PINs, and anything that creates,
updates or deletes. Pion reads whether a recovery key is escrowed, never the
key. Kandji does not tell a token which permissions it holds, so check-access
cannot warn about extra ones: check them yourself under the token's **Edit**.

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
2. **Make the token.** Choose **Add Token**, name it after the tool, such as
   Pion Detection, leave
   **Enable MCP** off, and choose **Create**. Copy the token: it is shown
   only once.
3. **Give it its permissions.** Choose **Next**, then **Configure**, tick
   only that tool's permissions above, and save.
4. **Add the tool** with the token. For the subdomain, give the part of the
   API URL before `.api.`, `kestrel` in `kestrel.api.kandji.io`, and choose
   the API address it ends with: `api.kandji.io` in the United States,
   `api.eu.kandji.io` in the European Union, or `api.iru.com`.

Repeat for each tool you want, each with a new token, then ask an agent to run
**check-access** on each.

### If you already use Kandji with Pion

Before a full fleet audit, ask an agent to run **check-access** on **Kandji
Audit**. If it reports missing categories, open the existing Audit token in
**Access › API tokens**, choose **Edit**, tick the categories you want it to
read and choose **Save**. Run **check-access** again on Audit. You can keep
the token already saved in Pion.

Check **Kandji Detection** separately. Its five Prism categories are **Launch
Agents and Daemons**, **Applications**, **System Extensions**, **Transparency
database** and **Local users**. Audit also uses those five. A refusal on one
token tells you nothing about the other token's permissions.

## What agents can do

With **Kandji Detection** and **Kandji Audit**:

- `devices` counts every device, or those of one platform: how many have
  MDM enabled, how many Macs have FileVault off or have not reported it,
  how many have not checked
  in for 30 days (or as many as asked), are marked missing, are in Lost
  Mode or have no assigned user, and how many are on each OS version and
  Blueprint. Give a platform and the oldest version your policy allows,
  such as Mac and 15.6, to count the devices below it. Devices needing
  attention are listed first, with their serial numbers and owners, among them
  those still assigned to someone archived in Kandji, such as a leaver.
- `device` reads one device by serial number or name, for a device an
  auditor sampled: its owner, Blueprint, enrolment, FileVault and whether
  its recovery key is escrowed, local accounts with administrators marked,
  installed profiles, activation and recovery locks, disks, how Iru EDR is set,
  and each Library Item and, on a Mac, each Parameter, failures first. It leaves
  out where a device in Lost Mode is.
- `fleet-records` gives one category of what Kandji keeps about your devices in
  full: every field for every device, and which devices gave nothing. With
  Kandji Audit it covers screen saver and hot corners, FileVault, certificates,
  installed profiles, activation lock, hardware, and each local account's
  password date, besides everything the other reads summarize. With Kandji
  Detection it covers only the five Prism categories listed above, even if
  the token has wider access.
- `app-permissions` lists which apps and programs may read every file, record
  the screen, control the Mac, watch the keyboard, or use the camera or
  microphone, and whether a person or your MDM allowed it.
- `local-users` lists the accounts on your Macs, with administrators, hidden
  accounts and those numbered like system accounts first. macOS's own accounts
  are left out.
- `vulnerabilities` lists the known vulnerabilities with the highest scores,
  marks those known to be exploited, or names the devices one CVE affects.
- `activity` reads the audit log for the last 7 days (up to 90): changes to
  Blueprints, Library Items and API tokens, views of sensitive data such as
  FileVault keys, and device enrolments and removals, with who did each and what
  changed.
  Changes to admins are not in it.
- `check-access` tries each permission once; see below.

With **Kandji Detection** only:

- `security-alerts` gives what needs looking at, which is also what wakes
  agents; see below.
- `startup-items`, `apps` and `system-extensions` read every Mac, group what is
  the same, and say how many Macs have it, which, and when Kandji first
  recorded it. What looks odd comes first, such as a startup item named as
  Apple's outside the system folders, one that downloads something as it
  starts, an unsigned app, or an extension your MDM does not allow; then what
  is on fewest Macs. Ask for the last few days to see only what is new, one
  serial number for one Mac, or a name to see who else has something.
- `threats` and `behavioral-detections` list what Iru EDR found, the file or
  process, and whether it was stopped.

With **Kandji Audit** only:

- `compliance` counts, for each Library Item of every Blueprint or of the
  Blueprints named, how many devices pass, fail, are pending or are out of
  scope, and names the devices failing any, with what the last audit said, and
  those pending. For Iru EDR it says which devices protect and which only detect.
  Devices still downloading, installing or applying an item count as
  pending.
- `security-settings` names the Macs with System Integrity Protection, the
  signed system volume, secure boot, Gatekeeper or the firewall off or not
  reported, those whose XProtect is older than the newest on your fleet, and
  those that reported nothing at all. Ask for all to get every Mac's settings.
  Kandji gives XProtect's version, not whether it is on or when its definitions
  were last updated.
- `admins` lists who administers the tenant, with their role, whether they
  are active and when they were added, for an access review.

With **Kandji Containment**, each for one device by its whole serial number:

| Command | What it does | How to undo it |
| --- | --- | --- |
| `lock-device` | Restarts a Mac to an unlock PIN. An iPhone or iPad locks to its own passcode. | Type the PIN at the Mac. An administrator reads it on the device's record in Kandji; Pion never shows it. |
| `shut-down-device` | Shuts the device down. | Someone turns it on by hand. |
| `enable-lost-mode`, `disable-lost-mode` | Locks an iPhone or iPad with a message, whoever knows its passcode, and ends that. | The other one. |
| `disable-remote-desktop`, `enable-remote-desktop` | Turns a Mac's Remote Management off, or on for every user. | The other one. |

`device` reads a device first, and `action-status` says whether it has carried
out a command yet.

## What wakes agents

Pion checks Kandji every five minutes while it is open and wakes the agents
Kandji Detection is assigned to for:

- malware Iru EDR found and did not quarantine;
- malicious behavior it saw and did not block;
- a new startup item that looks odd, such as one named as Apple's or one that
  downloads something as it starts. This needs no EDR, and is as quick as your
  Macs report to Kandji.

The alert note can include up to two file hashes, detection rule IDs or startup
item labels to help agents find the items that triggered it. One item can
account for alerts on several Macs.

Malware and malicious behavior never wait: agents are woken at the next check,
and again when either reaches another Mac. The same one found again on the same
Mac does not wake them until a day has passed without it.

Startup items are kept quieter. The same one on many Macs is one alert, and they
wake agents at most once an hour, with any that came meanwhile in the next. Agents
are not woken for what was quarantined or blocked, potentially unwanted files,
suspicions, startup items another Mac already had, or what a Mac came with in the
day after it enrolled; all of that can still be read when asked for.

When malware, malicious behavior or startup items cannot be read, agents are
woken once to say so, and once more after Pion restarts if they still cannot. If
you do not have Iru EDR, expect that for the first two.

Every agent the tool is assigned to is woken, so assign it to the one that should
watch your Macs.

## Isolating a Mac

Kandji's API cannot isolate a Mac from the network, so agents ask you to do it.
It needs Iru's Endpoint Detection and Response add-on and starts from a
detection, as [Iru's guide](https://docs.iru.com/en/endpoint/endpoint-detection-response-edr/device-isolation)
shows:

1. In Iru, open **Detections** and select the detection.
2. Beside the Mac, choose **… › Isolate device**, then **Partial Isolation**,
   and confirm with **Isolate Device**.
3. To undo it, choose the release globe beside the Mac, then **Restore Access**.

Partial Isolation keeps Iru's own connection, so the Mac can still be managed.
With Complete Isolation, releasing it is all you can do from afar.

## Counting devices

A device Kandji does not list is unmanaged as far as it knows: compare the
counts with your asset register.

## When something does not work

Ask an agent to run **check-access** on the tool that failed. It names the
token to review and tries each permission once, on the
first device, Blueprint and Library Item it finds, and says whether each
works and, if not, what to change. Kandji Containment's commands are tried on a
device that does not exist, so nothing is sent to yours.

- **"did not accept the token"**: the token is wrong or revoked, or the admin
  who made it was deleted. Make a new one and enter it again. Kandji may
  answer this way for a single missing permission too: when only some reads
  fail, tick the permission named for them.
- **"tick … on the … token"**: the token lacks that permission. Open it under
  **Access › API tokens**, choose **Edit** and tick it. The token's
  **Activity** shows what each save turned on.
- **"Only with Iru …"**: threats and behavioral detections need
  Iru's Endpoint Detection and Response, and vulnerabilities its Vulnerability
  Management, each bought separately. Without them, leave those permissions
  out; everything else works.
- **"could not reach Kandji"** or **"does not know this address"**: check
  the subdomain and API address against **Your organization's API URL**.
- **"used its 10,000 API requests for this hour"**: every token of the
  tenant shares that limit, including other integrations'. Wait an hour.

## Caveats

- Pion does not erase devices or delete accounts, as both destroy evidence.
- A command waits until the device next answers Kandji: a Mac that is off or
  offline is not locked until it is back.
- Locking or shutting down a device loses what is in its memory. Locking a Mac
  with Apple silicon older than macOS 11.5 deactivates it instead.
- Kandji lists what is installed, not what is running: it has no processes or
  network connections, and does not say who signed a startup item.
- What is on the Macs is as of each one's last report to Kandji. A Mac enrolled
  lately has everything on it recorded as new.
- What looks odd is a reason to look, not a finding: developers' tools often
  start through scripts, and unsigned apps may be your own.
- The fleet-wide reads stop after 30,000 records, `devices` after 3,000
  devices, and `compliance` after 20 Blueprints, 50 Library Items and 1,200
  devices for each item. Each says when it stopped short.
- Agents can ask for `everything` to read past those limits, and get it in the
  scripts they write. A full read can take minutes and spends more of the
  tenant's 10,000 requests an hour, which its other integrations share.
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

- the exact names of the permissions added for what is on the Macs, for Iru EDR
  and Vulnerability Management, and for the commands;
- that the date Kandji gives for a startup item, app or account is when it
  first recorded it;
- what a tenant without Iru EDR or Vulnerability Management answers;
- that a token with only the v2 Prism permissions reads what is on the Macs;
- that a command to a device that does not exist is refused differently with
  and without its permission, which is how check-access tells;
- that a detection's time is in UTC, as Iru gives no time zone with it;
- that Iru keeps the addresses threats and behavioral detections are read from,
  which it has marked for replacement;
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
