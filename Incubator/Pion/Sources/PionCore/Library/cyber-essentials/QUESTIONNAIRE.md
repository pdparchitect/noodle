# Cyber Essentials evidence questionnaire

One row per scope rule and per requirement of the five technical controls in NCSC's *Cyber Essentials: Requirements for IT Infrastructure* v3.3 (April 2026), so nothing is skipped. The wording is Pion's own and the reference numbers are Pion's; the requirements document and IASME's Danzell question set, both linked in GUIDE.md, are what the Certification Body assesses against.

How to use it:

- Every requirement applies to every device, account and cloud service in scope. One laptop without a firewall or one cloud account without MFA fails the requirement for the whole organisation.
- "Who to ask" names the usual role to request the evidence from; confirm the actual person with the champion, since small organisations combine roles. "Pion tools" names what can collect or check it; "—" means only a person can supply it. Record supplied documents as evidence too, naming who supplied them and when.
- Evidence is as of a date: the self-assessment describes the organisation on the day it is submitted, and a Plus audit tests it within three months of that.

## Scope

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| S.1 | Boundary | Is the whole organisation in scope, or a sub-set separated by a firewall or VLAN? Which business unit, network boundary and locations, and why is anything left out? | Scope statement agreed with the Certification Body, network diagram | IT admin | — |
| S.2 | End-user devices | Are all desktops, laptops, tablets, phones and thin clients that reach organisational data or services in scope? A scope without end-user devices is not accepted. | Device inventory with operating system and version | IT admin | CrowdStrike, Defender, SentinelOne; Entra (Intune), Google Workspace devices |
| S.3 | Bring your own device | Are personal devices that reach organisational data or services, including email, included? Devices used only for calls, texts or an MFA app are out of scope. | BYOD policy, device list from mobile management or sign-in records | IT admin | Entra (Intune), Google Workspace devices, Okta |
| S.4 | Home and remote working | Are home and remote workers' devices included, and routers the organisation supplies? Where the home router is the person's own, does each device run its own firewall? | Remote working policy, list of supplied routers, firewall settings on devices | IT admin | endpoint tools |
| S.5 | Cloud services | Is every cloud service that holds or processes organisational data in scope? Cloud services can never be excluded. For each, who provides which control, and where has the provider committed to it? | Cloud service inventory, shared responsibility notes, provider security statements | IT admin | identity tools for apps signed in through them; AWS, Google Cloud, Azure |
| S.6 | Third parties | Are accounts the organisation owns but suppliers or managed service providers use in scope, and devices the organisation lends to others? Can the organisation show externally managed services meet the controls? | Supplier account list, managed service agreements | IT admin, vendor owner | identity tools |
| S.7 | Servers and network devices | Are servers, firewalls, routers and wireless access points reachable from the internet included, with their firmware versions? | Server and network device inventory | platform lead | cloud tools; Shodan, Censys for what is exposed |
| S.8 | Web applications | Are commercial web applications the organisation uses in scope? Its own custom code is not, but its development should follow good practice. | Application inventory | engineering lead | — |

## 1. Firewalls

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| FW.1 | Every device protected | Is every in-scope device behind a correctly configured boundary firewall, or running its own software firewall where the organisation doesn't control the network? | Firewall status on each device type, boundary firewall model | IT admin | endpoint tools; cloud tools for security groups |
| FW.2 | Default passwords | Has every firewall's and router's default administrator password been changed to a strong, unique one, or remote administration disabled? | Configuration export or screenshot, password manager entry | IT admin | — |
| FW.3 | Admin interface | Is the administration interface unreachable from the internet? If reachable for a documented business need, is it protected by MFA or by an IP allow list plus managed passwords? | Admin access settings, business need record | IT admin | Shodan, Censys; Cloudflare |
| FW.4 | Inbound default | Are unauthenticated inbound connections blocked by default? | Default rule, security groups | platform lead | AWS, Google Cloud, Azure; Shodan, Censys |
| FW.5 | Approved rules | Is every inbound rule approved by an authorised person, with the business need written down? | Rule list with approver and reason | platform lead | cloud tools for the rule list |
| FW.6 | Unneeded rules | Are rules no longer needed removed or disabled? | Rule review record | platform lead | cloud tools |
| FW.7 | Untrusted networks | Do devices used on public wifi run a software firewall? | Endpoint firewall policy | IT admin | endpoint tools |

## 2. Secure configuration

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| SC.1 | Unneeded accounts | Are guest accounts and unused administrator accounts removed or disabled on every device and service? | Local and cloud account lists | IT admin | identity tools; cloud tools |
| SC.2 | Default passwords | Are default or guessable passwords changed everywhere? | Configuration standard, build checklist | IT admin | — |
| SC.3 | Unneeded software | Is unnecessary software, including utilities and network services, removed or disabled? | Standard build, software inventory | IT admin | endpoint tools |
| SC.4 | Auto-run | Is auto-run that executes files without the user's approval disabled? | Device policy | IT admin | endpoint tools; Entra (Intune) |
| SC.5 | Authentication first | Must users authenticate before reaching organisational data or services? | Sign-in configuration | IT admin | identity tools |
| SC.6 | Device unlocking | Does every device need a biometric, password or PIN to unlock, of at least 6 characters, protected by throttling to no more than 10 guesses in 5 minutes or by locking after no more than 10 attempts, or the vendor's default where that can't be set? Where the unlock credential also signs the user in, do the full password rules apply? | Device lock policy | IT admin | Entra (Intune), Google Workspace devices; endpoint tools |

## 3. Security update management

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| UM.1 | Licensed and supported | Is all software on in-scope devices licensed, and supported by a vendor who publishes when support ends? This includes operating systems, browsers, plug-ins, firmware and libraries. | Software inventory with support end dates | IT admin | endpoint tools; Tenable, Wiz; SecurityContext for packages |
| UM.2 | Unsupported software | Is unsupported software removed, or moved to a sub-set with no internet traffic at all? | Removal record, sub-set network rules | IT admin | Tenable, Wiz |
| UM.3 | Automatic updates | Are automatic updates turned on wherever possible? | Update policies | IT admin | Entra (Intune); endpoint tools |
| UM.4 | 14 days | Are fixes the vendor calls critical or high risk, scored 7 or more in CVSS v3, or with no severity given, installed within 14 days of release? An update fixing several issues counts if any one qualifies. | Patch reports with release and install dates, open vulnerabilities by age | IT admin, platform lead | Tenable, Wiz; endpoint tools; cloud tools |

## 4. User access control

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| UA.1 | Account approval | Is there a process to create and approve accounts, including accounts used by suppliers? | Joiner process, approved requests | IT admin, HR | identity tools |
| UA.2 | Unique credentials | Does every user sign in with their own credentials, with no shared accounts? | Account list | IT admin | identity tools |
| UA.3 | Leavers and inactivity | Are accounts removed or disabled when no longer needed, on leaving or after a set period of inactivity? | Leaver list against disable dates, inactive account report | IT admin, HR | Okta, Entra, Google Workspace |
| UA.4 | MFA | Is MFA on wherever it is available, and always on every cloud service? A cloud service offering MFA without it enabled fails the assessment. Does the password part of MFA have at least 8 characters, with no maximum length? | MFA enforcement for each service, users without MFA | IT admin | Okta, Entra, Google Workspace, Duo; AWS, Google Cloud, Azure; GitHub |
| UA.5 | Separate admin accounts | Do administrators use a separate account only for administration, never for email or browsing? | Admin account list, mailbox and browsing check | IT admin | identity tools |
| UA.6 | Privilege removal | Are administrative rights removed when no longer needed, such as after a role change? | Privileged role review | IT admin | identity tools; cloud tools |
| UA.7 | Password protection | Are passwords protected against guessing by MFA, by throttling to no more than 10 guesses in 5 minutes, or by locking after no more than 10 attempts? | Lockout and throttling settings | IT admin | identity tools |
| UA.8 | Password quality | Is password quality enforced technically, by MFA, or by a minimum of 12 characters, or 8 characters with a deny list of common passwords, with no maximum length? | Password policy settings | IT admin | identity tools |
| UA.9 | Supporting users | Are people helped to choose unique passwords, given a password manager or secure storage, and not forced into regular expiry or complexity rules? Is there a process to change a password promptly when compromise is suspected? | Guidance, password manager, password change procedure | IT admin | identity tools for expiry settings |

## 5. Malware protection

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| MP.1 | Active on every device | Is malware protection active and up to date on every in-scope device, by anti-malware software on Windows and macOS, or by application allow listing on any device? | Coverage against the device inventory | IT admin | CrowdStrike, Defender, SentinelOne |
| MP.2 | Anti-malware settings | Does anti-malware update as the vendor recommends, stop malware and malicious code running, and block malicious websites? | Policy settings | IT admin | endpoint tools |
| MP.3 | Allow listing | Where allow listing is used: are applications approved before deployment, is the approved list current, and are unsigned or invalidly signed applications blocked? Phones and tablets usually meet this through their app store. | Approved application list, signing policy | IT admin | Entra (Intune); endpoint tools |

## Cyber Essentials Plus

For Plus, the assessor tests the same controls on the organisation's systems within three months of the self-assessment, so the self-assessment must already be accurate.

- An external vulnerability scan of the organisation's internet-facing addresses. Check first with Shodan, Censys and the cloud tools what is exposed, and with Tenable what the scan will find.
- Internal checks on a sample of devices of each type and build: missing high or critical updates, malware protection, and that the account used day to day has no administrative rights.
- Tests that malicious files sent by email or opened in the browser are blocked or stopped.
- Checks that MFA is on for cloud services and that sign-ins are authenticated.

## Common reasons for failing

- **S.2, S.5** A scope that leaves out end-user devices or cloud services, or that doesn't match the devices and services the tools actually find.
- **S.3** Personal phones with work email treated as out of scope.
- **UA.4** A cloud service with MFA available but not enforced for every user, often an administrator, a service account or a little-used SaaS tool.
- **UA.5** Administrators using their admin account for email or browsing.
- **UM.1, UM.2** An unsupported operating system, browser or firmware anywhere in scope, often an old phone, a forgotten server or a router.
- **UM.4** A high or critical fix installed after more than 14 days, most often on servers, network devices or third-party applications that don't update themselves.
- **FW.2, FW.3** A router or firewall still on its default password, or with its admin page open to the internet.
- **MP.1** A device missing from the endpoint protection console.
- **SC.6** Phones or tablets without a lock, or with a PIN shorter than 6.
