<div align="center">

<img src="Support/AppIcon.png" alt="Pion" width="96">

# Pion

**AI-assisted cyber defence.**<br>
Catch threats, trace what happened and contain the damage with a team of AI agents,<br>
connected to your security stack. Investigations run on their own; containment waits for your approval.

<a href="https://github.com/pdparchitect/noodle/releases/download/pion-latest/Pion-arm64.dmg"><img alt="Download Pion for Mac" src="https://img.shields.io/badge/Download%20for%20Mac-1f2328?style=for-the-badge&logo=apple&logoColor=white" height="44"></a>

[Website](https://websecurify.com/pion) · [Get started](#get-started) · [Features](#features) · [Tools](#tools) · [Changelog](CHANGELOG.md) · [License](LICENSE.md)

</div>

<p align="center">
  <img width="100%" alt="Pion on a Mac: the team works an impossible-travel sign-in for the finance director. Five agents report the stolen session, the stealer and the files it read, and the case record beside them lists the findings, evidence and entities." src=".github/readme/hero.png" />
</p>

Open an Investigation and a team of agents works it with you: one leads, the others
trace sign-ins, read endpoint telemetry, check reputation and pull the logs. They record
what they find as they go, with the evidence behind it, and bring you what needs a
decision. When a response needs to cut off access, isolate a device or block an attacker,
**review and approve the action in Pion** and the agent carries it out.

**Computers and browsers are built in.** Create a Linux computer or connect a server over SSH,
open it from Pion’s sidebar, and give agents access to collect evidence files for
their investigations. Give agents browsers of their own to work in web consoles and pages.

Each agent runs on the [harness](https://github.com/pdparchitect/noodle/blob/main/docs/harness-setup.md)
you choose, with your own account: **Codex**, **Claude Code**, **GitHub Copilot**,
**Devin** and more. **Apple Intelligence** and **local models** can run on your Mac.
Mix harnesses across the team and choose a model for each agent.

<table>
  <tr>
    <td width="50%" valign="top">
      <img width="100%" alt="Two Cloudflare calls waiting for approval in Pion, beside the investigation that requested them." src=".github/readme/approvals.png"><br>
      <b>Approve the response.</b> Review what an agent wants to do and why before it runs.
    </td>
    <td width="50%" valign="top">
      <img width="100%" alt="The Detection group: the triage agent sums up the night's alerts and another offers a tuned detection rule." src=".github/readme/groups.png"><br>
      <b>Groups.</b> Standing teams for the work between incidents.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img width="100%" alt="A credential phishing Investigation with its Audit Log: every finding, piece of evidence and status change, and who made it." src=".github/readme/audit.png"><br>
      <b>Audit Log.</b> Every change to the case and who made it, only ever added to.
    </td>
    <td width="50%" valign="top">
      <img width="100%" alt="Welcome to Pion: sign in to Codex, Claude or Apple Intelligence to set up your team." src=".github/readme/welcome.png"><br>
      <b>Ready in minutes.</b> Sign in once and Pion sets up a starter team.
    </td>
  </tr>
</table>

## Get Pion

| App | What it does | Download |
| --- | --- | --- |
| **Pion** | AI-assisted cyber defence. | [![macOS 26 DMG](https://img.shields.io/badge/macOS_26-DMG-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/pion-latest/Pion-arm64.dmg) [![macOS 26 arm64](https://img.shields.io/badge/macOS_26-arm64-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/pion-latest/Pion-arm64.zip) |

Pion needs a Mac with Apple silicon and macOS 26 or later. Open the DMG and drag Pion to
**Applications**. Pion keeps itself up to date. To remove it, drag it from Applications to the Bin.

Pion is incubating: it works, and it changes quickly. Expect new features in most
releases, and the odd rough edge.

## Get started

1. Open Pion and sign in to a harness on the welcome screen. Pion sets up a starter team
   of agents and the group they share.
2. Connect the services your team should use in **Settings → Tools**, and assign each to the
   agents that need it.
3. Choose **File → New Investigation** (⌘N), say what happened, and pick the team. Or just tell
   an agent what you have seen: when it finds something worth a record, it opens the
   Investigation itself and leads it.
4. Review requests waiting on you in the sidebar. Approve a containment action to let the
   agent carry it out, or decline it.

For help connecting your stack, open **Help → Setup Guide**. **Help → User Guide** covers
the day-to-day work.

To add a computer, choose **File → New Linux Container** or **File → New SSH Connection**.
Assign it to an agent in the agent’s **Computers** tab. To add a browser, choose
**File → New Browser** and assign it in the agent’s **Browsers** tab.

<details>
<summary><b>Investigations, groups and agents</b></summary>

The sidebar lists your Investigations, most severe first, then your groups and your agents.
Pin what you use most, computers, browsers and applet categories included, from its menu, and drag
your pins into the order you want. Tasks waiting on you appear by default. In **View → Sidebar**, you can hide tasks or show
all open tasks. You can also show closed Investigations and your tools. Tool icons have
the same rounded corners as on their pages. A red dot marks a tool that needs you to sign in.

An Investigation is a conversation with its team, with an objective, a status, a severity
and a case record. One agent leads it; you own it. It starts unassessed until the lead sets
its severity from the evidence. The lead can bring in agents it already works with in
another group or Investigation, and take out those whose part is done; the Audit Log says
who it added or removed. The toolbar sets its status and edits its title, objective
and team. **Investigation → Close Investigation…** closes it as a false positive, resolved
or handed off, with a note; its agents can still read it, but no longer post or record in it.

Choose **Library** when creating or editing an Investigation to add guidance from
Compliance, Best Practices, Assessments and Procedures. Combine SOC 2 or ISO 27001
readiness, AWS or Google Workspace reviews, post-quantum readiness and containment
guidance. Add **Pion Setup and User Guides** from Guides so the team can say what a
tool needs, such as the role or permission to ask an administrator for. Search or use the **Category** menu to browse a category or show **Selected**
items, and use the switches to add or remove them. Each includes requirements and a report template that the team can read;
the selected guidance stays read only, and completed work belongs to the Investigation.

A group is a standing team you talk to outside any Investigation, such as detection
engineering or threat research. Each agent also has a conversation of its own with you.

To move agents or groups to another Mac, choose **File → Export…**. Selecting a group
includes its messages and all its agents. Click **Export…** and choose a folder.
Pion archives the exported agents and groups on this Mac. On the other Mac,
choose **File → Import…** to bring them in.

Write in the field at the bottom; Return sends. Mention an agent with @. The plus attaches
files, and the microphone (⌘⇧D) turns what you say into text to read over before sending.

</details>

## Features

- **Investigations** with a lead agent, a team, a severity and a status you control.
  Hover over the bars in Investigations and Assets to see severity, or in Threats to see risk.
  For open items, three orange bars mean High and four red bars mean Critical.
- **A case record** beside each one: findings with the evidence they cite, evidence with the
  query that produced it, the entities involved, and the links between them: how one asset can
  reach another, and the controls that stop it.
  Evidence IDs, link IDs and asset icons sit beside the first line of each item.
- **An Audit Log** of every change to the case, only ever added to.
- **Assets** in **Window → Assets**: every host, identity and service the investigations recorded,
  across all of them, ranked by the severity of the open investigations they are in, with the
  findings and evidence that name each one. Services that share only an IP address stay separate.
  Filter by kind, severity and when they were last seen.
- **Threats** in **Window → Threats** ranks scenarios by likelihood and business impact.
  Follow the arrows along the highlighted route from the entry point to the target.
  Each step must grant the access the next one requires. A lead can rate ordinary use
  and administrative access to the same asset separately.
  See how well each step is supported, what the team still assumes and which single change
  would reduce risk most after accounting for other routes. Leads decide target impact.
  Filter by status and impact, or search by asset name, Investigation title or reference.
  Click **Access needs review** to edit and send a follow-up to the relevant Investigation.
  Click the link under **Block First** to see the affected threats and the evidence for that link.
  Any agent can check the combined Assets and Threats summaries. Only members can open
  an Investigation’s full case record.
- **Groups** of agents for the work between incidents.
- **Tasks** waiting on you in the sidebar, with search and follow-up in **Window → Tasks**.
- **Linux computers and SSH connections**, built into Pion: open them from the sidebar
  and assign them to agents to collect evidence files for their investigations.
- **Browsers**, built into Pion, each with its own sign-ins, history and downloads: browse in
  them from the sidebar and assign them to agents to read and work in web pages.
- **Woken by alerts** from your identity, endpoint, cloud and code services: assigned agents
  read new security events and decide what needs investigating, without waiting for a prompt.
- **Security audits** of accounts, roles, credentials and exposed resources, alongside
  incident response and threat intelligence lookups.
- **Approvals**: agents investigate freely; a change that cuts off access or deletes something
  waits for you, at the top of the sidebar and in a notification, and runs only once you approve it.
- **Your own AI**: mix hosted harnesses on your accounts with Apple Intelligence and local models.
- **Native and fast**: voice input, attachments, annotations, Quick Look, notifications.

## Computers

Create a Linux computer or connect a server over SSH directly in Pion. Select it in the
sidebar to open its detail view, and choose which agents can access it in each agent’s
**Computers** tab.

An assigned agent can start and stop its computers, run commands in them, and move files
between them and its workspace to examine alongside the logs and findings from your
security tools.

## Browsers

Create a browser with **File → New Browser**. Each one keeps its own sign-ins, history,
bookmarks and downloads. Select it in the sidebar to browse in it, and choose which agents
can use it in each agent’s **Browsers** tab.

An assigned agent can open pages in its browsers, read them, fill in forms, take screenshots
and download files into its workspace. When a page needs a sign-in, sign in yourself in that
browser in Pion and the agent carries on. Pause a browser’s agents from its menu in the sidebar.

## Applets

Ask an agent to turn an Investigation into an interactive timeline or prepare a dashboard
for a briefing. Click the preview in the conversation to open the applet in its own window.
To find it again, click the **Shared** stack in the conversation toolbar or look under
**Applets** in the sidebar. You can also open an applet link from another app on this
Mac. It opens the current version in Pion.

Applets run offline on this Mac. Ask the agent to refresh the figures when you need an
update. In **Settings → Storage**, choose **Applets** to see what each one has saved.
Close the applet before removing its saved data.

## Tools

Connect your stack in **Settings → Tools**. Detection connections read your environment;
separate containment connections let agents respond after approval. Assign each connection
to the agents that need it, and add multiple accounts of the same service side by side.

Each service’s **Setup Steps** explain how to connect it and the least access to give it.
Many built-in tools can also check their access and tell you what is missing.

| | |
| --- | --- |
| **Reputation and intel** | VirusTotal, Shodan, Censys, GreyNoise, CrowdSec CTI, AbuseIPDB, AlienVault OTX, urlscan.io, Hunt.io Detection, Hunt.io, Have I Been Pwned, Cloudflare Radar |
| **Attack surface** | crt.sh, DNS, NVD, cve.now, SecurityContext, Tenable |
| **Identity** | Okta Detection, Okta Containment, Microsoft Entra ID Detection, Microsoft Entra ID Containment, Google Workspace Detection, Google Workspace Audit, Google Workspace Containment, Duo Detection, Duo Containment |
| **Endpoint and email** | CrowdStrike Falcon Detection, CrowdStrike Falcon Containment, Microsoft Defender XDR Detection, Microsoft Defender XDR Containment, SentinelOne Detection, SentinelOne Containment, Proofpoint TAP |
| **Logs and monitoring** | Splunk, Elastic, Microsoft Sentinel, Sumo Logic, Grafana, Sentry, Datadog Audit, Tracebit |
| **Tickets, on-call and policies** | Jira, Linear Audit, ServiceNow, PagerDuty, Opsgenie, Confluence, Notion Audit |
| **Devices and passwords** | Jamf Pro Detection, Jamf Pro Audit, Jamf Pro Containment, Kandji Detection, Kandji Audit, Kandji Containment, 1Password |
| **Compliance platforms** | Vanta, Drata |
| **Google Workspace content** | Google Drive, Google Docs, Gmail, Google Calendar |
| **Cloud and code** | AWS Detection, AWS Containment, Google Cloud Detection, Google Cloud Audit, Google Cloud Containment, Microsoft Azure Detection, Microsoft Azure Containment, Cloudflare Detection, Cloudflare Containment, Vercel Detection, Vercel Containment, Vercel, Fastly Detection, Fastly Audit, Fastly Containment, Wiz, GitGuardian, GitHub Detection, GitHub Audit, GitHub Containment, GitLab, Bitbucket |

You can also connect any MCP server. For services with separate detection and containment
connections, set each up with its own account or credentials and the access its Setup Steps
ask for. The [service guides](docs/tools) explain account setup, permissions, plan requirements
and caveats; the **Setup Guide** in the Help menu brings them together.

## License

Source available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md): free to
read, use and change for noncommercial purposes. This is not an open-source license.
Porting or translating the code to another language, by hand or with AI, doesn't remove the
license. For commercial use, contact [contact@websecurify.com](mailto:contact@websecurify.com).
Pion is built on [Noodle](https://github.com/pdparchitect/noodle), which is source available
under the Functional Source License.

## Project

[Website](https://websecurify.com/pion) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Noodle](https://github.com/pdparchitect/noodle) · [Rook](https://github.com/pdparchitect/rook) · [@pdp on X](https://x.com/pdp)
