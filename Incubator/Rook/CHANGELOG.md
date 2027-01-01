# Changelog

## [Unreleased]

### Fixed

- Messenger only offers bots the option to request a tool when their host can handle the request.

## [0.21.2] - 2027-01-01

### Changed

- Updated the Hub code shared with Noodle.

## [0.21.1] - 2027-01-01

### Changed

- Updated the Hub code shared with Noodle.

## [0.21.0] - 2027-01-01

### Added

- Drag folders from Finder onto the Folders sheet to add several at once.

### Changed

- Updated the Hub connection code to recognise controller support in Library listings.
- Private requests for files or secrets have a purple lock and outline until you answer or the request ends.

## [0.20.0] - 2026-12-31

### Added

- Run `messenger --version` to see the version and build that came with Rook.
- Type `:` and a name in a message or comment to find an emoji. Press Return or Tab to choose it. The `@` list also narrows as you type.
- Show Rook in the menu bar, in Settings > General. Its icon turns red while an open Mission is critical, and pulses while agents work on one. Its menu lists your recent open Missions with their severity, and your computers with their status: click one to open it.

### Changed

- Private shares now end after one use, one hour or one day. Anything shared without an end expires one day after you first open the updated Rook app.

## [0.19.1] - 2026-12-31

### Fixed

- A file shared for one use that the bot still has open says so on its card, and you can remove it.
- Files from private shares that a stopped command left behind are deleted.

## [0.19.0] - 2026-12-30

### Added

- Send a message from the command palette (⌘K): type @, an agent’s name and your message, such as @James have a look, then Return. It goes to that agent and the conversation opens. # does the same for a Mission or group.
- Pin computers beside your Missions, agents and groups: right-click one in the sidebar and choose Pin.
- Drag your pins in the sidebar to put them in the order you want, in the list or as icons.
- Computers are in the sidebar’s search by name.
- Usage has a **Tasks** measure: how many tasks your agents completed over the period, counted once each from this version on, with the average tokens and cost per task.
- Share files and secrets, such as an API key, with an agent privately in your own conversation with it: choose **Share Privately…** from the + beside the message field. An agent can ask for them too, and its message has **Share…** and **Decline**. What you share is encrypted, kept out of the conversation and the agent’s workspace, and goes after one use, an hour, a day or when you remove it.

### Changed

- New Linux Container is now New Container.

### Fixed

- What you pin on this Mac shows at once on the devices that use it as a Hub, and what you pin there shows here.
- Holding ↑ or ↓ in the command palette (⌘K) moves through the whole list, not by one row.

## [0.18.5] - 2026-12-29

### Changed

- Searches in sheets use the system’s own search field, and in the Tasks window search is a button until you use it.

## [0.18.4] - 2026-12-29

### Changed

- Updated the computer code Rook shares with Noodle. Nothing changes in how you use it.

## [0.18.3] - 2026-12-28

### Changed

- Updated the computer connection and live view code Rook shares with Noodle. Nothing changes in how you use it.

## [0.18.2] - 2026-12-28

### Fixed

- A link to a device on your own network, such as http://router/ or an address written as http://127.1/, no longer gets a preview, which opened the page without asking.

### Security

- Restricted bots can no longer read the arguments and environment of your other running programs, where keys are sometimes passed.

## [0.18.1] - 2026-12-27

### Fixed

- A comment in a conversation shows the message it quotes and your own words as messages show them, with bold and links, instead of with their Markdown, such as `**`. Comments already sent show this way too.

## [0.18.0] - 2026-12-26

### Changed

- On your phone and other devices joined in Settings → Hub, each agent now has one of Noodle’s drawn faces instead of a plain symbol, the starter team included. No two share one while any is left. An agent whose icon you change on a device keeps yours, and Rook’s own windows still show its marks.
- Agents keep tasks for what is still to be done, not for news. A task that waits on you is titled with the thing you need to do, such as “Pick a date for the offsite”, and its note says how and what happens next.
- Agents start sooner after Rook opens: each agent’s workspace is brought up to date once at launch instead of twice.

## [0.17.0] - 2026-12-23

### Changed

- Agents on Claude Code no longer schedule cloud agents, send notifications to the Claude app, share guides or publish plugins through the Claude account, and no longer keep Claude Code's own hidden memory or in-session schedules. Rook turns these off for every agent: agents remember in their own memory file and wake themselves with Rook's wakes, which survive restarts.
- Agents on other harnesses no longer act on the person's accounts or keep hidden memories either: Copilot sends no session to the GitHub account's history and runs without its built-in GitHub servers, and restricted Copilot agents keep Copilot Memory off; Muse runs with contributor mode off whatever the person set; Grok Build runs without its own memory, cloud agents or feedback tool; and Codex keeps its memories off.

## [0.16.0] - 2026-12-21

### Added

- **Settings → Hub** lets your phone and other Macs join Rook as they would a Noodle Hub and talk to its agents, groups and Missions from Noodle. **Share** shows them everything or only what you choose, chosen with **Choose…** in Settings or **Share With My Devices** in a conversation’s menu; sharing a group shares its agents too. Tools and computers stay managed in Rook.
- Command Palette (⌘K, changeable in Settings → Keybindings) switches to any Mission, group, agent or computer and runs commands, such as Edit, Show Graph, Close Mission, Archive, Delete, or Start and Stop for a computer, on the one you're in. Start with > for commands only, @ for agents, # for groups and Missions or ! for computers.
- The Usage window can group by **Profile**, breaking usage down by each harness login, the Default one included, and counting a temporary fallback login apart. Usage from before this version shows as Earlier Records.
- A Claude Code profile, the Default one included, can sign in with Amazon Bedrock instead of a Claude subscription. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Agents on the profile restart on Bedrock.
- A Codex profile, the Default one included, can sign in with Amazon Bedrock instead of ChatGPT. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Agents on the profile restart on Bedrock with the same models.
- An agent on Amazon Bedrock whose model the AWS account cannot use now says so, naming the model and region, instead of asking you to sign in again.
- An OpenCode profile, the Default one included, can sign in with Amazon Bedrock instead of OpenCode’s own sign-ins. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Agents on the profile restart on Bedrock’s models.
- An OpenCode profile on Amazon Bedrock lists only the Bedrock models its AWS account can run in the profile's region.
- OpenCode signs in from Settings instead of Terminal: choose a provider, then enter its key or sign in in the browser. An OpenCode without this falls back to the Terminal command.
- A bot waiting for sign-in signs in from its own window: Sign In… opens the sign-in of the login it runs on, for every harness and for Amazon Bedrock, instead of Settings. Its notification opens the bot's conversation.
- Pauses read by how much they need you: a suspended bot's line is grey, a usage limit orange, and a pause only you can fix stays red.

### Fixed

- A agent that moved to another login because its own ran out of usage starts there again after a relaunch, without saying so again in its conversation, until its own login’s usage comes back.
- A agent paused because its fallback login needs signing in says so, such as “Paused: usage limit reached · Bedrock needs sign-in”, and offers Sign In… for that login instead of Kick; once it is signed in, here or in Settings, the agent continues on it.
- Usage from harnesses that include cached tokens in their input, as newer versions of the Agent Client Protocol do, now counts those tokens as cache reads instead of new input.
- FX usage now keeps tokens read from the cache apart from new input. They counted as new input before, so FX agents used up their budgets far too fast.
- Usage now includes what Codex subagents use, which was left out, so an agent’s budget counts it too.
- Usage no longer counts a Claude Code session’s whole history again each time its agent restarts, which inflated tokens and cost several times over, most of all on Amazon Bedrock. Usage recorded before this version keeps the inflated figures.

## [0.15.1] - 2026-12-18

### Fixed

- Agents retrying at the same time no longer skip an available profile when another agent or Settings checks the same login.

## [0.15.0] - 2026-12-16

### Added

- Agents can check the progress of their active tool calls, including calls from background scripts.
- Agents can report how long a tool connection took, including request counts, rate limits and retry waits where available.

### Changed

- Click an agent in **Assigned To** or **Alerts** on a tool’s page to open its profile. Only × removes the assignment.
- Reopening a tool page within a minute reuses its list of tools. The list stays visible during the next refresh.
- A tool connection that needs signing in again now says to reconnect it in Tools.

### Fixed

- Agents skip fallback profiles that cannot confirm sign-in and announce a switch only once the new harness is ready. If no fallback is available, they wait for usage to reset.
- Exporting an agent or group whose name has a slash now works, and the export is named without characters Windows doesn't allow in file names, such as a colon.

## [0.14.2] - 2026-12-14

### Changed

- Tables in messages look as they do in Noodle, with a line between rows and long cells wrapping to three lines.
- Signing in to an MCP server that has no client registration now also works when the server refuses Rook's published client details but takes any client ID: Rook checks this before the browser opens and signs in with its own name as the client ID.

### Fixed

- Add Annotation (⇧⌘A) works on text selected in a table, as it does in the rest of a message.

## [0.14.1] - 2026-12-12

### Changed

- Square tool icons in the sidebar now have the same rounded corners as on tool pages.
- File › Export… now lets you search for agents and groups, then choose a folder. A group moves with its messages and all its agents. File › Import… brings them in on another Mac.
- The Audit Log shows the first three lines of a long entry, with Show More for the rest. View › Audit Log hides kinds of entry, such as approvals, from every Mission's log until you show them again.
- Searching for agents, tools, computers or browsers to add looks in their names and descriptions and finds every word you type in any order.
- Tasks show an agent's Markdown as plain text.
- With a lead, an agent named by its full name without the @, as picking it after typing @ writes it, hears your message with the lead too, and the other agents now wait five seconds rather than three.
- An agent running in Claude Code adds no Claude attribution to its commits or pull requests: no Co-Authored-By line, pull request text or session link.
- An archived agent's or group's picture in Settings stays gray but now opens its profile, with Unarchive and Delete, which asks first.

### Fixed

- Agents get a reminder naming the updated tool skills to reread, even when their descriptions stay the same.
- An evidence item's chevron stays beside its title when you open it, rather than sliding down the item.

## [0.14.0] - 2026-12-10

### Added

- An agent named in a message, with @ or by its full name, shows in the accent colour, and clicking the name opens the agent's profile.

### Changed

- File › Export Agents… packs the agents chosen into one `.noodleexport`, and File › Import Agents… brings in all of them; `.noodlebot` bundles can no longer be imported.

### Fixed

- The @ menu in the message field shows each agent's own mark, as everywhere else in the app, rather than a coloured picture from Noodle.
- Bold, italic, code and links in a table's cells and headings show as they do in the rest of a message, rather than as the Markdown that wrote them.

## [0.13.0] - 2026-12-08

### Added

- File › Export Agents… and Import Agent…, as in Noodle: exporting packs agents to move to another Mac and archives them here, and importing brings one in under its own ID, with its memory and its conversation.

### Changed

- Findings in the Case inspector are easier to read: more space between lines and around each card, softer claim text, and the recorder and evidence quieter.
- View › Background chooses the window's tint: Crimson, as before, or Black, each keeping the window dark whatever the Mac's appearance, or None, which follows the Mac. A tint turned off before is None.
- View › Background's Glyphs effect is now Dither: drifting clouds drawn in fine dots, as a one-bit picture is, with a soft band sweeping across them. It is the background a new window starts with, and the one Glyphs becomes if it was chosen.
- Agent and group pictures are quieter: each chess piece is now a simple shape (the pawn a sphere, the knight an L, the bishop a diamond, the rook a cube, the queen a pyramid, the king a cone) on a faint, see-through disc of Rook's red.

### Fixed

- Switching the Mac between light and dark while the app is open redraws the conversation in the new appearance, rather than leaving white text on a light window.
- Dragging an attachment out of a conversation no longer fails with “couldn't be saved in the folder NoodleAttachmentDrag…”.
- Agents no longer wait about two seconds each time they run python3, git or another of macOS's developer tools from /usr/bin.

## [0.12.0] - 2026-12-05

### Added

- Local Models offers Qwen4 35B-A3B and its OpenUncensored and OBLITERATED editions for text and tool calls on Macs with at least 48 GB of memory.

- Launch a separate local Rook instance with its own data alongside Rook Dev.

### Changed

- In Harness settings, the Profiles link shows how many additional profiles you’ve configured for each harness.
- The sidebar shows tasks waiting on you by default.

### Fixed

- Fixed a package conflict that prevented the Mac app from building with built-in computers.
- JSON attachments keep their original contents when sent or downloaded. Files with the same attachment ID in different conversations open the correct copy.
- Messenger confirms saved messages and keeps their files if the inbox check or conversation timestamp update fails. An interrupted file import can be retried with the same ID.
- Recording a delayed voice call or shared message keeps the conversation’s most recent activity time.
- Reactions on a message that also appears in imported history now update the visible copy.
- Bots can read a large Messenger inbox in batches. Messages and reactions stay unread until their batch is collected.
- Bots can page through older Messenger history even when an earlier import duplicated a message. Messenger reports an error if the requested page boundary is missing.
- Repeated Codex token reports during a session no longer inflate recorded usage or trigger spending limits early.
- Reloading after a bot’s spending budget is reset no longer counts usage from just before the reset and pauses the bot again.
- Removing a tool connection preserves other pending sign-in deletions. Cleanup checks which connections are still saved before deleting credentials.
- When a bot restarts, it is notified of wakes that fired before it could read them.
- A damaged item in the Share queue no longer blocks delivery of other items.
- The Activity window’s scrollbar thumb has fully rounded ends.

## [0.11.1] - 2026-12-03

### Changed

- Agent instructions group shared folders by conversation and preserve each team's description when several teams share a path.

- Refresh README screenshots and highlight Kali and SSH computers, mission scope, network logs and AI choices.

## [0.11.0] - 2026-12-03

### Added

- Open **Window › Tasks** to browse, search and follow up on your agents’ tasks.

- The member picker shows each agent’s public description below its name, with its location beside the name when available.

- Right-click a tool in the Mac sidebar to edit or remove its connection.

## [0.10.0] - 2026-11-28

### Added

- Devin is a harness, off until turned on in **Settings › Harness**, leaving out the plugins and MCP servers added to the Devin account, with its self-updates turned off.
- **Settings › Harness** shows the GitHub account Copilot is signed in to.
- Old agent sessions are cleaned up: once a day, Rook deletes the Claude Code, Codex, Grok Build, FX, OpenCode and Devin sessions an agent has not used for a week, keeping the one it is in, and gives the space back to the disk; sessions left behind by a harness the agent used before go too. Codex, OpenCode and Devin delete their own, started briefly when nothing is running; Codex history they cannot delete goes once untouched for a week. The Usage window's Disk measure has **Clean Up Sessions** to do it now.
- The daily cleanup also deletes the temporary files an agent's harness and the agent itself leave behind, once nothing has touched them for a week.

### Changed

- Claude Code agents no longer sync the skills and plugins enabled on the claude.ai account, which are for the person's own Claude sessions and include browser and computer skills for tools an agent does not have, and the copies already in each agent are removed.
- Codex agents no longer download OpenAI's plugin catalog or the plugins installed on the ChatGPT account, which are made for ChatGPT and which no agent used, and the copies already in each agent, tens of megabytes apiece, are removed.

## [0.9.0] - 2026-11-26

### Added

- GitHub Copilot is a harness, off until turned on in **Settings › Harness**, with its usage reports to GitHub and its self-updates turned off.

### Changed

- Agents' harnesses run with their usage and error reports to Anthropic, OpenAI, xAI and Meta turned off, using each one's own setting and the standard DO_NOT_TRACK.
- A Mission's audit log no longer lists what its gateway stopped; every connection, allowed or stopped, stays in its Network Log. An address the gateway keeps closed because it serves names both in and out of scope is now said once in the Mission's conversation, so the team sees why a target does not answer.

## [0.8.0] - 2026-11-25

### Added

- **Help › Setup Guide** and **Help › User Guide** open PDF guides published with each release, also linked from the download page: the Setup Guide for whoever prepares Rook for a team, and the User Guide for the people using Rook. Both grow as the documentation does.
- Before Rook is first used, after its welcome, it explains the risks of running autonomous attacking agents and asks you to type “I understand the risks” to accept them; Quit is the only other way out. It asks once.
- A Mission has a Scope: one rule per line, such as `*.example.com`, `example.com`, `203.0.113.0/24` or an address, with `deny` in front of anything out of scope. Its agents are told the scope with the objective, again whenever it changes, and when they read the Mission. Only the champion sets it, and the audit log keeps each version.
- A Mission's Linux computers reach the network only through a gateway of its own, which lets through its scope, the services opened under Exceptions and package sources such as Kali's, and stops everything else. Every kind of scan crosses it as it would without one. What it stops goes in the Mission's audit log, once per address, as do addresses that a name in scope and a denied one share. A computer added to a Mission, or taken out, moves at once; one in no Mission uses the network as before. A Mission's gateway holds up to three running computers.
- Exceptions, under Scope in a Mission, open services beyond the scope, such as lookup sites. They are never targets, and the agents are told only that there are some.
- A Mission keeps its gateway's logs in its folder, and so in its export: `network.log` with every connection and probe its computers made, allowed or stopped, named after the lookup that found it, and `dns.log` with every lookup and its answers. Show Network Log and Show DNS Log, in a Mission's context menu, open each in a window that follows it as it grows.
- The Scope and Exceptions editors say under the text what a line may be.

### Changed

- The welcome stamps ROOK on the screen letter by letter, in the red lettering of Rook's artwork, each letter landing with a jolt, before the steps to get started appear.
- A new Rook starts with the Grid background moving behind its window; View › Background still turns it off. A background picked before is kept.

## [0.7.0] - 2026-11-25

### Changed

- Markdown attachments open in a window of their own, laid out with headings, lists, tables and code; Preview and Source in its header switch between that and the text as written. Metal shaders open there too, playing or as their source. Both annotate as any other preview.

## [0.6.0] - 2026-11-25

### Changed

- A computer's terminal and files are slightly see-through, so Rook's window shows behind them.

### Fixed

- Settings › Storage is as wide as Rook's other settings instead of a narrow column.
- A computer that cannot be made, started or upgraded says why, as when the Mac's disk is full. Rook showed nothing, so an upgrade that failed looked as if it had done nothing.
- Computers offer Upgrade when a newer Rook image is published, as in Noodle Computer: the sidebar says Upgrade available, and Upgrade is in the computer’s context menu and Edit Computer. The upgrade shows its progress in a window of its own. Rook never checked, so computers kept the image they were made with.
- Rook’s Shell and Desktop computers are called rook-computer, and sudo in them no longer warns “unable to resolve host”.
- Upgrading a computer from the Ubuntu-based images to the Kali-based ones no longer breaks it, with programs such as nmap missing their libraries. Home folders and /workspace come across; programs you installed need installing again.
- Kali's nmap, and other network tools Kali installs with extra permissions, start instead of failing with “Operation not permitted”, even with sudo.

## [0.5.0] - 2026-11-24

### Added

- Computers: Rook runs Linux computers itself and reaches servers over SSH, with Noodle Computer's own views. Make them with New Computer in the main window, where they are listed under Computers as agents are and open on their terminal, files or desktop. Choose a Mission's computers in Edit Mission, beside its team; they show at the top of its conversation, and its agents use them, run commands and move files, only while it is open. One computer can serve several Missions. Settings › Storage shows what they take up and reclaims space, as in Noodle Computer. New Shell and Desktop computers start from Rook's own images, with Rook's welcome and a crimson desktop.
- Help › License opens Rook's licence.

### Changed

- Restricted agents are siloed: they reach the network only for their harness's own model services and sign-in, so a web page, a package download or any other address a tool asks for is refused. An agent given unrestricted access is not siloed.

## [0.4.0] - 2026-11-23

### Added

- Agents can ask for the tool catalogue with `messenger --list-tool-catalogue`, as in Noodle and Pion; Rook offers no tools yet, so the list is empty.

### Changed

- The send button is Noodle's: an outline arrow while there is nothing to send, and a white arrow on the accent colour once there is.
- In Settings › Tools, the line between two connections ends where their status ends, instead of running to the edge.
- Agent and group marks are drawn in two shades of Rook's red accent in place of white on grey: a deep disc with a light piece on a dark window, a pale disc with the accent's piece on a light one, so the sidebar carries the app's colour, each piece stays easy to tell apart and the marks do not read as buttons.
- The window carries a faint wash of Rook's red accent over both the Frosted and Solid backgrounds, in place of plain grey; View › Background › Tint turns it off for a plain window.
- The app icon's ivory rook is shaded gently, lit from crown to base, on its flat crimson tile, and the rook is drawn as Pion's pawn is, in parts on the pawn's body and base, on a crimson tile in place of the rose.
- Rook's accent is a crimson in place of the dusty rose, so its buttons, marks and window read as the red team.
- The Mission graph is frosted glass with Rook's crimson wash, whichever background the window uses, instead of solid grey.

## [0.3.0] - 2026-11-22

### Added

- Local Models offers Qwen3.5 122B-A10B for Macs with 96 GB of memory or more, and Qwen3.8 27B Uncensored, with its refusals removed for security and incident response work, from 32 GB.
- A Mission's lead can bring in agents it already works with in another group or Mission, and take out those whose part is done, so a Mission an agent opens no longer stays with that agent alone. The Audit Log records each change in the lead's name. A group's lead can do the same in its group.

### Changed

- View › Sidebar offers As List and As Icons. Missions, agents, groups and optional tool connections use compact pictures in Noodle’s sidebar rows and icon grid.
- Local models and image generation run on a newer MLX, with its fixes to Qwen and Gemma tool calls and Qwen's reasoning across turns, and faster prompt reading for Qwen3.5, Qwen3.6 and Qwen3.8.

## [0.2.0] - 2026-11-21

### Changed

- Unrestricted access is off until turned on with `defaults write com.pdparchitect.rook AllowUnrestrictedAccess -bool true`; until then Settings › Bots hides it, and agents that had it run restricted, keeping it for when it is turned on.

### Fixed

- A link's card under your own message lines up with the right edge of the message, not partway in.
- A tool that works again wakes the agents it is assigned to and tells them, so one waiting on it retries and carries on; nothing told them before. That is when it is signed in again after failing or being signed out, and when a failed tool comes back by itself: a call that works shows it, and every five minutes a failed tool is checked. Its tools are listed in their skills before they are told, even if it never listed them before; its failure mark clears, and its activity says it is working again and who was told.

## [0.1.0] - 2026-11-20

### Added

- Explore mission attack graphs with selectable, draggable nodes, highlighted connections and spaced directional layouts. The translucent frosted panel resizes with even 48-point margins, closes with Escape, and supports scrolling, fit-to-view and pinch or button zoom with sharp rendering.
- Pan mission graphs by holding the middle mouse button, with a four-way drag cursor until release. Mouse-wheel scrolling zooms the graph while trackpad scrolling stays unchanged. The graph opens as a native modal sheet, dimming the parent window and blocking its toolbar until dismissed.
- A scenario step can open a Mission's attack graph, so `exposed-git` photographs it.
- The README shows Rook at work, in screenshots retaken over its banner artwork with `scripts/readme-shots.sh`.

### Fixed

- Release verification recognises Rook's own update channel instead of expecting Noodle's.
