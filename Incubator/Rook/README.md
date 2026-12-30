<div align="center">

<img src="Support/AppIcon.png" alt="Rook" width="96">

# Rook

**Autonomous red team.**<br>
Find and demonstrate attack paths, with the evidence to explain what is at risk.<br>
AI agents work from Kali computers or your SSH servers, with a shared case record and attack graph.

<a href="https://github.com/pdparchitect/noodle/releases/download/rook-latest/Rook-arm64.dmg"><img alt="Download Rook for Mac" src="https://img.shields.io/badge/Download%20for%20Mac-1f2328?style=for-the-badge&logo=apple&logoColor=white" height="44"></a>

[Website](https://websecurify.com/rook) · [Get started](#get-started) · [Features](#features) · [Changelog](CHANGELOG.md) · [License](LICENSE.md)

</div>

<p align="center">
  <img width="100%" alt="Rook on a Mac: a proven Mission against an exposed .git. The agents report a live AWS key in the history and two read-only paths to the production database, and hold for the champion's go-ahead, while the case record beside them lists the findings, evidence and entities." src=".github/readme/hero.png" />
</p>

Open a Mission and a team of agents works it with you: one leads, the others map the
target, probe the web app and follow where a finding leads. They record what they find as
they go, with the evidence behind it, and join the hosts, accounts, credentials and
artifacts into an attack graph. Give the Mission its own Linux computers or an SSH jump
box, and follow the work through their terminals, files and desktops. Set its scope and
rules of engagement; the team is instructed to ask before intrusive steps, and Rook’s
network access for its Linux computers is limited to that scope, supporting services
and package sources.

Each agent runs on the [harness](https://github.com/pdparchitect/noodle/blob/main/docs/harness-setup.md)
you choose, with your own account: **Codex**, **Claude Code**, **GitHub Copilot**,
**Devin** and more. **Apple Intelligence** and **local models** can run on your Mac.
Mix harnesses across the team and choose a model for each agent.

<table>
  <tr>
    <td width="50%" valign="top">
      <img width="100%" alt="The Mission's attack graph: the leaked key, the accounts and credentials it unlocks, and the hosts, bucket and backup they reach, joined by how one led to the next." src=".github/readme/graph.png"><br>
      <b>Attack graph.</b> Every host, account, credential and artifact, and how one leads to the next.
    </td>
    <td width="50%" valign="top">
      <img width="100%" alt="The Mission with its Audit Log: every entity, link, finding and status change, and which agent made it." src=".github/readme/audit.png"><br>
      <b>Audit Log.</b> Every change to the case and who made it, only ever added to.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img width="100%" alt="An internal pentest in Rook, with an SSH jump box and a separate Linux analysis computer assigned to the Mission." src=".github/readme/computers.png"><br>
      <b>Computers for the engagement.</b> Work from an SSH jump box and keep collected evidence on a separate Linux computer.
    </td>
    <td width="50%" valign="top">
      <img width="100%" alt="Welcome to Rook: sign in to Codex, Claude or Apple Intelligence to set up your team." src=".github/readme/welcome.png"><br>
      <b>Ready in minutes.</b> Sign in once and Rook sets up a starter team.
    </td>
  </tr>
</table>

## Get Rook

| App | What it does | Download |
| --- | --- | --- |
| **Rook** | Autonomous AI red teaming. | [![macOS 26 DMG](https://img.shields.io/badge/macOS_26-DMG-B84756?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/rook-latest/Rook-arm64.dmg) [![macOS 26 arm64](https://img.shields.io/badge/macOS_26-arm64-B84756?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/rook-latest/Rook-arm64.zip) |

Rook needs a Mac with Apple silicon and macOS 26 or later. Open the DMG and drag Rook to
**Applications**. Rook keeps itself up to date. To remove it, drag it from Applications to the Bin.

Rook is incubating: it works, and it changes quickly. Expect new features in most
releases, and the odd rough edge. Use it only against systems you are authorized to test.

## Get started

1. Open Rook and sign in to a harness on the welcome screen. Rook sets up a starter team
   of agents (a lead operator, recon, and web and app) and the group they share.
2. Choose **File → New Computer** to create a Kali shell or desktop, or connect a server
   over SSH.
3. Choose **File → New Mission**, give it an objective and a scope, and pick its team and
   computers. Use **Exceptions** for lookup services it needs beyond the target scope.
4. Tell the team to begin. Follow its findings in the case record and open **Graph** in the
   toolbar to explore how they connect.

For help preparing an engagement, open **Help → Setup Guide**. **Help → User Guide** covers
the day-to-day work.

<details>
<summary><b>Missions, groups and agents</b></summary>

The sidebar lists your Missions, most severe first, then your groups and your agents.
Pin what you use most, computers included, from its menu, and drag
your pins into the order you want. Tasks waiting on you appear by default. In **View → Sidebar**, you can hide tasks, show
all open tasks, or include closed Missions. Choose **Show Tools** to see your connections
with the same rounded icons as on their tool pages.

A Mission is a conversation with its team, with an objective, a scope, a status, a severity
and a case record. One agent leads it; you own it. The scope lists what its agents may
target, one rule per line (`*.example.com`, `example.com`, `203.0.113.0/24`, or `deny` in
front of anything out of scope); they are told it with the objective. The Mission's Linux
computers reach only that scope, the services you open under **Exceptions** and package sources;
everything else is stopped. **Show Network Log** and **Show DNS Log**, in the Mission’s
context menu, show its connections and lookups as they happen. The logs travel with an
export of the Mission, along with its case record, conversation and attachments.

A Mission starts unassessed until the lead sets its
severity from the evidence. The lead can bring in agents it already works with in another
group or Mission, and take out those whose part is done; the Audit Log says who it added or
removed. The status menu in the toolbar moves it between open, active
and proven, and **Close Mission…** closes it as demonstrated, not exploitable or reported,
with a note; its agents can still read it, but no longer post or record in it.

A group is a standing team you talk to outside any Mission. Each agent also has a
conversation of its own with you.

To move agents or groups to another Mac, choose **File → Export…**. Selecting a group
includes its messages and all its agents. Click **Export…** and choose a folder.
Rook archives the exported agents and groups on this Mac. On the other Mac,
choose **File → Import…** to bring them in.

Write in the field at the bottom; Return sends. Mention an agent with @. The plus attaches
files, and the microphone (⌘⇧D) turns what you say into text to read over before sending.

</details>

## Features

- **Missions** with a lead agent, a team, a severity and a status you control.
- **A case record** beside each one: findings with the evidence they cite, evidence with the
  command that produced it, and the hosts, services, accounts, credentials and artifacts involved.
- **An attack graph** of how those connect, which agents read and build on as they work.
- **An Audit Log** of every change to the case, only ever added to.
- **Groups** of agents for standing work between Missions.
- **Kali computers and SSH servers**: assign computers to a Mission for its agents to run
  commands and move files; open their terminals, files or desktops inside Rook.
- **Enforced network scope** for a Mission’s Linux computers, with target rules, exclusions
  and separate exceptions for supporting services. SSH servers use their own network access.
- **Network and DNS logs** that follow the engagement live and stay with its export.
- **Rules of engagement** in the objective: tell the team what needs your go-ahead.
- **Tasks** you can browse, search and follow up on in **Window → Tasks**.
- **Your own AI**: mix hosted harnesses on your accounts with Apple Intelligence and local models.
- **Native and fast**: voice input, attachments, annotations, Quick Look, notifications.

## License

Source available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md): free to
read, use and change for noncommercial purposes. This is not an open-source license.
Porting or translating the code to another language, by hand or with AI, doesn't remove the
license. For commercial use, contact [contact@websecurify.com](mailto:contact@websecurify.com).
Rook is built on [Noodle](https://github.com/pdparchitect/noodle), which is source available
under the Functional Source License.

## Project

[Website](https://websecurify.com/rook) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Noodle](https://github.com/pdparchitect/noodle) · [Pion](https://github.com/pdparchitect/pion) · [@pdp on X](https://x.com/pdp)
