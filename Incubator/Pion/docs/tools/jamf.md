---
guides: [setup]
---

# Jamf Pro

Pion has two Jamf Pro tools, each added with an API client of its own. Both
only read:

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

**Jamf Pro Detection** works with Jamf Cloud and with a server you run. Audit
comes in two kinds: **Jamf Pro Audit** for Jamf Cloud, such as
`kestrel.jamfcloud.com`, and **Self-Hosted Jamf Pro Audit** for a server you
run, at the address you open it at with its port, such as
`https://jamf.example.com:8443`.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Jamf Pro limits what Pion can do

Pion reaches Jamf Pro at the host or address you give with an **API
client**: a client ID and client secret made under **Settings › System ›
[API roles and clients](https://learn.jamf.com/bundle/jamf-pro-documentation-current/page/API_Roles_and_Clients.html)**. It keeps them in this Mac's Keychain, sends
them only to that server's `/api/v1/oauth/token` to get a short access token,
and sends only that token, as `Authorization: Bearer …`, with each read.

The API client reaches what its **API roles** allow, so the role is what
limits Pion. Give each tool a role and a client of its own:

| Privilege | Why | Detection | Audit |
| --- | --- | --- | --- |
| **Read Computers** | Needed. Lists Macs with their general, hardware, operating system, disk encryption, security, user, configuration profile, app, service and local account details. | Yes | Yes |
| **Read Mobile Devices** | For iPhones, iPads and other mobile devices. Leave it out if Jamf Pro manages none; the `mobile-devices` tool then says it is refused. | No | Yes |

Give the role no other privilege. Don't add **View Disk Encryption Recovery
Key**: Pion reads whether FileVault is on and whether the recovery key is
valid, never the key itself. check-access names any privilege the client holds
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
not apply outside its tools, so keep the role to the read privileges above.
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
   privileges** add **Read Computers**, and for Audit **Read Mobile
   Devices**.
2. **Make the client.** On the **API Clients** tab, choose **New**, name it
   after the tool too, add that role under **API Roles**, and give **Access
   Token Lifetime** a short time such as 600 seconds. Save, choose **Edit**,
   then **Enable API Client**, and save again.
3. **Make the secret.** Choose **Generate Client Secret** and **Create
   Secret**, and copy the **Client ID** and **Client Secret**. Jamf Pro shows
   the secret only once.
4. **Add the tool** with both. For **Jamf Pro Audit**, give the host you open
   Jamf Pro at, without `https://`, such as `kestrel.jamfcloud.com`. For
   **Jamf Pro Detection** and **Self-Hosted Jamf Pro Audit**, give the whole
   address, with `https://`, its port and any path, such as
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

With both:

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

A device Jamf Pro does not list is unmanaged as far as it knows: compare the
counts with your asset register.

## When something does not work

Ask an agent to run **check-access**. It says which Jamf Pro version answers,
lists one Mac, and for Audit one mobile device, and says whether each works
and, if not, what to change. For Detection it also says whether Jamf Pro
collects apps, services and local accounts.

- **"None of the Macs read lists any"**: Jamf Pro is most likely not set to
  collect it; see What Jamf Pro collects.

- **"did not accept the API client"**: the secret is wrong, was generated
  again, or the client is disabled. Enable it, generate a new secret and
  enter both again.
- **"may not read Macs"** or **"may not read mobile devices"**: add **Read
  Computers** or **Read Mobile Devices** to the client's role. A role newly
  added to the client needs a new secret first.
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

## What to check on a live account

These follow Jamf's API reference, but were tested only against stand-ins:

- that Jamf Pro lists an API client's privileges when check-access asks
  whose token it is; check-access leaves that line out when it does not;
- how Jamf Pro names active services, and whether some carry a number that
  makes the same one look different on each Mac;
- that a self-hosted server issues tokens at `/api/v1/oauth/token` below the
  address and port it is opened at.
