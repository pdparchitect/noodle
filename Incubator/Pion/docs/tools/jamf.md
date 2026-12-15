---
guides: [setup]
---

# Jamf Pro

Pion has three Jamf Pro tools, each added with an API client of its own. The
first two only read:

- **Jamf Pro Detection** looks for what should not be on your Macs: apps,
  background services and local accounts across the whole fleet, with what is
  odd or on one Mac only first, and Macs with their protections off.
- **Jamf Pro Audit** reads how Macs, iPhones and iPads are set up: their
  operating system versions, when they were last in touch, FileVault and data
  protection, System Integrity Protection, Gatekeeper and firewall, local
  accounts, and who uses them. Agents use it for evidence that endpoints are
  managed, encrypted and patched, as SOC 2 (CC6.1, CC6.8), ISO 27001 (A.5.9,
  A.7.9, A.8.1) and Cyber Essentials (secure configuration, security update
  management) ask.
- **Jamf Pro Containment** locks, restarts or shuts down a device, puts an
  iPhone or iPad in Lost Mode or takes it out, and turns a Mac's Remote
  Management off or on. Each command waits for your approval.

**Jamf Pro Detection** and **Jamf Pro Containment** work with Jamf Cloud and
with a server you run. Audit comes in two kinds: **Jamf Pro Audit** for Jamf
Cloud, such as `kestrel.jamfcloud.com`, and **Self-Hosted Jamf Pro Audit** for
a server you run, at the address you open it at with its port, such as
`https://jamf.example.com:8443`.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Jamf Pro limits what Pion can do

Pion reaches Jamf Pro at the host or address you give with an **API
client**: a client ID and client secret made under **Settings › System ›
[API roles and clients](https://learn.jamf.com/bundle/jamf-pro-documentation-current/page/API_Roles_and_Clients.html)**. It keeps them in this Mac's Keychain, sends
them only to that server's `/api/v1/oauth/token` to get a short access token,
and sends only that token, as `Authorization: Bearer …`, with each
request.

The API client reaches what its **API roles** allow, so the role is what
limits Pion. Give each tool a role and a client of its own:

| Privilege | Why | Detection | Audit | Containment |
| --- | --- | --- | --- | --- |
| **Read Computers** | Needed. Lists Macs with their general, hardware, operating system, disk encryption, security, user, configuration profile, app, service and local account details. | Yes | Yes | Yes |
| **Read Mobile Devices** | For iPhones, iPads and other mobile devices. Leave it out if Jamf Pro manages none; the `mobile-devices` tool then says it is refused. | No | Yes | Yes |
| **View MDM command information in Jamf Pro API** | Needed to send any command and to see what became of it. The one named **Send MDM command information in Jamf Pro API** does not do. | No | No | Yes |
| **Send Computer Remote Lock Command**, **Send Computer Restart Command**, **Send Computer Shut Down Command**, **Send Computer Remote Desktop Command** | The commands for Macs. Leave out any you never want sent. | No | No | Yes |
| **Send Mobile Device Remote Lock Command**, **Send Mobile Device Restart Device Command**, **Send Mobile Device Shut Down Command**, **Send Mobile Device Lost Mode Command** | The commands for iPhones and iPads. Leave out any you never want sent. | No | No | Yes |

Give the role no other privilege. Don't add **View Disk Encryption Recovery
Key**: Pion reads whether FileVault is on and whether the recovery key is
valid, never the key itself. Don't add the **Remote Wipe** commands either:
Pion never erases a device. check-access names any privilege the client holds
beyond those its tool needs, where Jamf Pro lists them, and says which can
reveal secrets and which can change Jamf Pro or its devices.

**Roles take effect with a new secret.** Adding a role to a client, or taking
one away, counts only after the client's secret is generated again.
Changing the privileges of a role the client already has counts at once.

**To revoke Pion's access**, open the API client and choose **Disable API
Client**, or delete it. Generating a new secret stops the old one.

## Optional temporary credentials

Jamf Pro offers `temporary-credentials`. With your sidebar approval, Pion
obtains a fresh access token from the API client and saves it privately for
direct API calls. The client ID and secret stay in Pion.

Direct calls have whatever the client's API role allows; Pion's own limits do
not apply outside its tools, so keep the role to the privileges above.
This is the client's usual token exchange, so it needs no extra privilege and
has no separate Pion minting switch. Decline the request to keep access
through the tools. The token lasts the client's **Access Token Lifetime**.

## What Jamf Pro collects

Jamf Pro leaves out some of what Detection looks for until you turn it on, and
Detection says so when it finds none. Under **Settings › Computer management ›
[Inventory collection](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Configuring_the_Computer_Inventory_Collection_Settings)**, choose
**Edit** and have it collect:

- **local user accounts**, and hidden ones, for `local-users`;
- **active services**, for `services`;
- apps kept outside `/Applications`, for `apps`: add search paths for them
  under **Software**. Without them, an app run from somewhere else is not
  listed at all.

Each Mac reports them at its next inventory, which then takes longer and
stores more.

## Setting it up

1. **Make the role.** In Jamf Pro, open **Settings › System › [API roles and
   clients](https://learn.jamf.com/bundle/jamf-pro-documentation-current/page/API_Roles_and_Clients.html)**, choose the **API Roles** tab and **New**. Name it
   after the tool, such as Pion Detection, and in **Jamf Pro API role
   privileges** add **Read Computers**, for Audit **Read Mobile Devices**
   too, and for Containment those in its column above.
2. **Make the client.** On the **API Clients** tab, choose **New**, name it
   after the tool too, add that role under **API Roles**, and give **Access
   Token Lifetime** a short time such as 600 seconds. Save, choose **Edit**,
   then **Enable API Client**, and save again.
3. **Make the secret.** Choose **Generate Client Secret** and **Create
   Secret**, and copy the **Client ID** and **Client Secret**. Jamf Pro shows
   the secret only once.
4. **Add the tool** with both. For **Jamf Pro Audit**, give the host you open
   Jamf Pro at, without `https://`, such as `kestrel.jamfcloud.com`. For
   **Jamf Pro Detection**, **Jamf Pro Containment** and **Self-Hosted Jamf Pro
   Audit**, give the whole address, with `https://`, its port and any path, such as
   `https://kestrel.jamfcloud.com` or `https://jamf.example.com:8443`.

Repeat for each tool you want, each with a new client, then ask an agent to
run **check-access** on each.

## What agents can do

With **Jamf Pro Detection**:

- `apps` lists the apps across the fleet, with where each is, its bundle ID
  and how many Macs have it. Those in odd places, such as `/Users/Shared` or a
  hidden folder, come first, then those on fewest Macs. Asked for one app by
  name, it tells its versions apart.
- `services` lists the background services running on the Macs by name, rare
  ones first, leaving out those named as Apple's unless asked.

With both Detection and Audit:

- `local-users` lists the local accounts, leaving out macOS's own, with
  administrators and odd ones first and the Macs each is on.
- `computers` counts every Mac: how many are managed, encrypted with
  FileVault, out of touch for 30 days (or as many as asked), and on each
  macOS version, with System Integrity Protection, Gatekeeper and the
  firewall turned off, automatic login on, and FileVault recovery keys Jamf
  Pro found invalid. Give the oldest macOS version your policy allows, such
  as 15.6, to count the Macs below it. Macs needing attention are listed
  first, with their serial numbers and owners.
- `computer` reads one Mac by serial number or name, for a device an auditor
  sampled: its owner, enrolment, last inventory, macOS build, encryption and
  protections, the configuration profiles installed on it and its local
  accounts, administrators marked.
- `check-access` tries each read once; see below.

With **Jamf Pro Audit**:

- `mobile-devices` does the same as `computers` for iPhones, iPads and other
  mobile devices: managed and supervised, passcode set and compliant, data
  protection, jailbreaks, and the iOS or iPadOS version.

With **Jamf Pro Containment**, each for one device by its whole serial number:

| Command | What it does | To undo it |
| --- | --- | --- |
| `lock-device` | Restarts a Mac to an unlock PIN Pion makes up. An iPhone or iPad locks to its own passcode. | Type the PIN at the Mac; see below. |
| `restart-device` | Ends what is running. What starts by itself starts again. | Nothing to undo. A Mac with FileVault waits for someone to sign in. |
| `shut-down-device` | Turns the device off. | Someone turns it on by hand. |
| `enable-lost-mode`, `disable-lost-mode` | Locks an iPhone or iPad with a message, whoever knows its passcode, and ends that. | The other one. |
| `disable-remote-desktop`, `enable-remote-desktop` | Turns a Mac's Remote Management off, and on again. | The other one. |

`action-status` says whether the device has carried out the last commands sent
to it. `computer` and `mobile-devices` are there too, to read a device before
acting on it.

**A locked Mac's PIN** is never shown in a conversation. An administrator whose
account has **View Computer Device Lock Pin** reads it on the Mac's record in
Jamf Pro. In case Jamf Pro does not show it, Pion keeps a copy in the agent's
workspace and names the file when it locks the Mac. Delete it once the Mac is
unlocked.

A device Jamf Pro does not list is unmanaged as far as it knows: compare the
counts with your asset register.

## When something does not work

Ask an agent to run **check-access**. It says which Jamf Pro version answers,
lists one Mac, and for Audit one mobile device, and says whether each works
and, if not, what to change. For Detection it also says whether Jamf Pro
collects apps, services and local accounts. For Containment it says which
commands the client may send, and sends none.

- **"None of the Macs read lists any"**: Jamf Pro is most likely not set to
  collect it; see What Jamf Pro collects.

- **"did not accept the API client"**: the secret is wrong, was generated
  again, or the client is disabled. Enable it, generate a new secret and
  enter both again.
- **"may not read Macs"** or **"may not read mobile devices"**: add **Read
  Computers** or **Read Mobile Devices** to the client's role. A role newly
  added to the client needs a new secret first.
- **"not held, so that command is refused"**: add the privilege named to the
  Containment client's role, unless you never want that command sent.
- **"Nothing was sent"**: the serial number is not exactly one device's, Jamf
  Pro no longer manages it, or the device does not take that command.
- **"could not reach Jamf Pro"**: check the host or address, and for a
  self-hosted server its port, usually 8443, and that this Mac may reach it.
- **"does not answer the inventory API"**: the server is too old for the
  inventory API Pion reads. Jamf Cloud always has it; upgrade a self-hosted
  server.

## Caveats

- Jamf Pro lists what is on a Mac and does not judge it. Nothing here finds
  malware by itself, and Jamf Pro Detection wakes no agent.
- Of a service Jamf Pro gives only the name, not what it runs. It does not say
  who signed an app, or when anything first appeared, so agents can only tell
  what is new by comparing with what they found before. App permissions, such
  as full disk access, are not read.
- Each population reads 2,000 devices unless an agent asks for everything. Until
  then a larger fleet is counted from the first 2,000, and the result says so.
- What Jamf Pro knows is as fresh as each device's last inventory: a Mac out
  of touch for weeks shows the settings it had then.
- The minimum version applies to iOS and iPadOS; Apple TV, Apple Watch and
  Vision Pro are counted but not judged by it.
- A Mac whose FileVault is still encrypting, or waits for a restart to start,
  counts as unknown and is listed as not yet finished.
- A command is only sent: a device obeys when it next answers, so one that is
  off or offline is not locked until it is back.
- Locking, restarting or shutting down a device loses what is in its memory.
  Jamf Pro cannot isolate a Mac from the network.
- A Mac with Apple silicon before macOS 11.5 takes no PIN when locked. It
  restarts to Recovery until an administrator signs in there with a network
  connection.
- Lost Mode, and restarting or shutting down an iPhone or iPad, work only when
  it is supervised.
- Pion never erases a device, as that destroys evidence. Do it in Jamf Pro.

## What to check on a live account

These follow Jamf's API reference, but were tested only against stand-ins:

- that Jamf Pro lists an API client's privileges when check-access asks
  whose token it is; check-access leaves that line out when it does not;
- how Jamf Pro names active services, and whether some carry a number that
  makes the same one look different on each Mac;
- that a self-hosted server issues tokens at `/api/v1/oauth/token` below the
  address and port it is opened at;
- that Jamf Pro shows the PIN Pion chose for a locked Mac. Lock a spare Mac
  first, read its PIN in Jamf Pro and unlock it;
- that a restart or shutdown needs nothing more than its own privilege.
