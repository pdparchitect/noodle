# Changelog

## [Unreleased]

### Fixed

- Messenger only offers bots the option to request a tool when their host can handle the request.

## [0.33.0] - 2027-01-01

### Added

- Applets from agents you share appear on your paired iPhone. They run offline in Pion on your Mac and share its saves. The page fits your phone or switches to a wide view.

## [0.32.1] - 2027-01-01

### Changed

- Updated the noodlet and Hub code shared with Noodle.

## [0.32.0] - 2027-01-01

### Added

- Point to a noodlet card in a conversation to play its silent preview.
- Drag folders from Finder onto the Folders sheet to add several at once.

### Changed

- Select or point to a game card to see if it lacks controller support.
- Private requests for files or secrets have a purple lock and outline until you answer or the request ends.

## [0.31.0] - 2026-12-31

### Added

- Run `messenger --version` to see the version and build that came with Pion.
- Type `:` and a name in a message or comment to find an emoji. Press Return or Tab to choose it. The `@` list also narrows as you type.
- Pion's menu in the menu bar lists your computers, each with its status: click one to open it.

### Changed

- Private shares now end after one use, one hour or one day. Anything shared without an end expires one day after you first open the updated Pion app.

## [0.30.0] - 2026-12-31

### Added

- Keep Pion running, in Settings > General: Pion opens at login, and again if it crashes or is force quit. While it stays closed or stops responding, a notification tells you after five minutes and then every hour. Until you turn it on, General is marked and the sidebar offers it.
- Show Pion in the menu bar, in Settings > General. Its icon takes the color of your most severe open Investigation, red for critical and orange for high, and pulses while agents work on one. Its menu lists your recent open Investigations with their severity: click one to open it.

### Fixed

- A file shared for one use that the bot still has open says so on its card, and you can remove it.
- Files from private shares that a stopped command left behind are deleted.

## [0.29.0] - 2026-12-30

### Added

- Send a message from the command palette (⌘K): type @, an agent’s name and your message, such as @James have a look, then Return. It goes to that agent and the conversation opens. # does the same for an Investigation or group.
- Pin computers, browsers and applet categories beside your Investigations, agents and groups: right-click one in the sidebar and choose Pin.
- Drag your pins in the sidebar to put them in the order you want, in the list or as icons.
- Computers, browsers and applets are in the sidebar’s search by name, and applets are in the command palette (⌘K) too.
- Usage has a **Tasks** measure: how many tasks your agents completed over the period, counted once each from this version on, with the average tokens and cost per task.
- Share files and secrets, such as an API key, with an agent privately in your own conversation with it: choose **Share Privately…** from the + beside the message field. An agent can ask for them too, and its message has **Share…** and **Decline**. What you share is encrypted, kept out of the conversation and the agent’s workspace, and goes after one use, an hour, a day or when you remove it.

### Changed

- File → New Linux Container is now File → New Container.

### Fixed

- What you pin on this Mac shows at once on the devices that use it as a Hub, and what you pin there shows here.
- Holding ↑ or ↓ in the command palette (⌘K) moves through the whole list, not by one row.

## [0.28.3] - 2026-12-30

### Fixed

- An applet kept off your local network is kept off it however a local address is written.
- A browser tab left waiting on a page’s alert closes once nobody has used it for a while, as other tabs do.
- Very long page titles and addresses are shortened when saved, so they can’t stop a browser saving its tabs.

## [0.28.2] - 2026-12-29

### Changed

- Search in Applets, Assets, Threats and Tasks is a button until you use it, and searches in sheets use the system’s own search field.

## [0.28.1] - 2026-12-29

### Changed

- An applet’s right-click menu keeps related items together.
- The library’s cards no longer say HTML. A running applet says so on its picture.

### Fixed

- An applet’s symbol sits in the middle of its icon. It was slightly off, most often to the left.

## [0.28.0] - 2026-12-28

### Added

- Applets such as players and games can have a mini window that floats over other apps and stays fully interactive.

### Fixed

- An applet’s video opens in picture in picture instead of sticking in its own window.
- Buttons at the top of an applet with a hidden title bar take clicks over their whole height.

## [0.27.2] - 2026-12-28

### Fixed

- A link to a device on your own network, such as http://router/ or an address written as http://127.1/, no longer gets a preview, which opened the page without asking.

### Security

- Restricted bots can no longer read the arguments and environment of your other running programs, where keys are sometimes passed.

## [0.27.1] - 2026-12-27

### Fixed

- A comment in a conversation shows the message it quotes and your own words as messages show them, with bold and links, instead of with their Markdown, such as `**`. Comments already sent show this way too.

## [0.27.0] - 2026-12-26

### Added

- A consent phish scenario covering a full working day. An app grant alert becomes a critical Investigation of about 30 messages, with a full case record, a threat route that a control blocks, and the containment Library item. A related alert is worked in the same case and an unrelated one gets its own Investigation. Calls are held for approval, and the Team chat, the lead's and triage's direct conversations, a forensic computer, a browser, tasks and older closed Investigations fill out the rest.
- From your phone, approve an agent’s calls to a tool for 15 minutes, 1 hour, 4 hours or the rest of today, and stop it again, as in Pion’s own Approvals. Calls approved this way go into the audit log as before, and quitting Pion still ends every such approval.

### Changed

- On your phone and other devices joined in Settings → Hub, each agent now has one of Noodle’s drawn faces instead of a plain symbol, the starter team included. No two share one while any is left. An agent whose icon you change on a device keeps yours, and Pion’s own windows still show its marks.
- Agents work a new alert or report in an Investigation they are in only when it concerns the same incident or shares an entity or actor with its case. An unrelated one gets its own Investigation instead of piling onto an open one.
- Agents keep tasks for what is still to be done, not for news. A task that waits on you is titled with the thing you need to do, such as “Pick a date for the offsite”, and its note says how and what happens next.
- Agents start sooner after Pion opens: each agent’s workspace is brought up to date once at launch instead of twice.

### Fixed

- Google Workspace Detection no longer wakes agents every few minutes for apps that ask for one permission at a time, such as Ashby's Gmail and Calendar add-ons. Each grant is now compared with everything the user had already granted that app, so only access the app did not hold yet wakes them.
- Google Cloud Detection no longer wakes agents when GKE adds nodes to a cluster, as spot and autoscaled node pools do all day. VMs made with GPUs still wake them, whoever makes them.

## [0.26.0] - 2026-12-23

### Changed

- Agents on Claude Code can no longer make Claude artifacts, the pages Claude Code can publish on claude.ai. Pion turns the feature off for every agent, whatever is enabled on the person’s claude.ai account, so an agent’s work stays in its conversations.
- Agents on Claude Code no longer schedule cloud agents, send notifications to the Claude app, share guides or publish plugins through the Claude account, and no longer keep Claude Code's own hidden memory or in-session schedules. Pion turns these off for every agent: agents remember in their own memory file and wake themselves with Pion's wakes, which survive restarts.
- Agents on other harnesses no longer act on the person's accounts or keep hidden memories either: Copilot sends no session to the GitHub account's history and runs without its built-in GitHub servers, and restricted Copilot agents keep Copilot Memory off; Muse runs with contributor mode off whatever the person set; Grok Build runs without its own memory, cloud agents or feedback tool; and Codex keeps its memories off.
- Agents can start and stop their assigned computers, run commands in them and upload files to them, as in Noodle, instead of only listing them and downloading files.

### Fixed

- A Claude Code agent on Amazon Bedrock whose sign-in has ended now pauses with “Paused: sign-in needed” and offers Sign In…, and continues once you sign in, instead of showing as ready while every turn fails with “Could not load AWS credentials”.

## [0.25.0] - 2026-12-21

### Added

- **Settings → Hub** lets your phone and other Macs join Pion as they would a Noodle Hub and talk to its agents and groups from Noodle. They see only what you share, chosen with **Choose…** in Settings or **Share With My Devices** in a conversation’s menu, unless you set **Share** to Everything; sharing a group shares its agents too. Investigations, tools, computers and browsers stay in Pion.
- Command Palette (⌘K, changeable in Settings → Keybindings) switches to any Investigation, group, agent, computer or browser and runs commands, such as Edit, Close Investigation, Archive, Delete, or Start and Stop for a computer, on the one you're in. Start with > for commands only, @ for agents, # for groups and Investigations or ! for computers and browsers.
- **Fastly Detection** reads a Fastly account's event log, the addresses Next-Gen WAF flagged and the requests it kept, DDoS attacks and services. It wakes its agents for high-risk changes, such as new tokens, user and role changes, two-factor authentication turned off or new logging endpoints, and for DDoS attacks.
- **Fastly Audit** checks whether two-factor authentication and SSO are required, users and roles, API and automation tokens, each service’s backends, HTTPS and logging endpoints, TLS certificates and configurations, and Next-Gen WAF modes.
- **Fastly Containment** blocks addresses through a service’s ACL or Next-Gen WAF and removes only the blocks it made. It also purges cached content, rolls a service back, revokes tokens and switches Next-Gen WAF to blocking, each after your approval. Each Fastly tool connects with its own API token.
- A Claude Code profile, the Default one included, can sign in with Amazon Bedrock instead of a Claude subscription. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock.
- An OpenCode profile, the Default one included, can sign in with Amazon Bedrock instead of OpenCode's own sign-ins. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock's models.
- An OpenCode profile on Amazon Bedrock lists only the Bedrock models its AWS account can run in the profile's region.
- OpenCode signs in from Settings instead of Terminal: choose a provider, then enter its key or sign in in the browser. An OpenCode without this falls back to the Terminal command.
- A bot waiting for sign-in signs in from its own window: Sign In… opens the sign-in of the login it runs on, for every harness and for Amazon Bedrock, instead of Settings. Its notification opens the bot's conversation.
- Pauses read by how much they need you: a suspended bot's line is grey, a usage limit orange, and a pause only you can fix stays red.
- Applets show as cards with their previews, as in Noodle Applet's library, and their search sits on the right of the toolbar.
- A Codex profile, the Default one included, can sign in with Amazon Bedrock instead of ChatGPT. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock with the same models.
- An agent on Amazon Bedrock whose model the AWS account cannot use now says so, naming the model and region, instead of asking you to sign in again.
- The Usage window can group by **Profile**, breaking usage down by each harness login, the Default one included, and counting a temporary fallback login apart. Usage from before this version shows as Earlier Records.

### Fixed

- A agent that moved to another login because its own ran out of usage starts there again after a relaunch, without saying so again in its conversation, until its own login’s usage comes back.
- A agent paused because its fallback login needs signing in says so, such as “Paused: usage limit reached · Bedrock needs sign-in”, and offers Sign In… for that login instead of Kick; once it is signed in, here or in Settings, the agent continues on it.
- Usage from harnesses that include cached tokens in their input, as newer versions of the Agent Client Protocol do, now counts those tokens as cache reads instead of new input.
- FX usage now keeps tokens read from the cache apart from new input. They counted as new input before, so FX agents used up their budgets far too fast.
- Usage now includes what Codex subagents use, which was left out, so an agent’s budget counts it too.
- Usage no longer counts a Claude Code session’s whole history again each time its agent restarts, which inflated tokens and cost several times over, most of all on Amazon Bedrock. Usage recorded before this version keeps the inflated figures.

## [0.24.0] - 2026-12-18

### Added

- Agents can share offline dashboards and presentations as applets. Open them from their message or the conversation’s Shared menu, or select a category under **Applets** in the sidebar to browse and search by title or description.
- Applet links opened from other apps on this Mac open directly in Pion.
- Usage lists computer and applet storage separately. Settings → Storage lets you review and remove saved applet data.
- Google Cloud Audit can list policies set directly on the connected organisation, folder or project and check how a named constraint applies there after inheritance and defaults.

### Changed

- Kandji and Google Workspace alert notes give agents up to two identifiers to help them find what triggered the alert.
- Agents get guidance on checking progress and finding the reason a long scripted read failed.

### Fixed

- Pion recognises newer Claude Code installations again and can check their version and profile sign-in status.
- Agents retrying at the same time no longer skip an available profile when another agent or Settings checks the same login.
- When a Google Workspace revocation names only the user or only the app, unchanged grants for unrelated users or apps stay quiet.

## [0.23.0] - 2026-12-16

### Added

- Ask an agent how a background tool call is progressing. For Google Workspace audit reports, it can tell you how many pages and records it has read so far.
- In **Settings → Tools**, click **Assignments** to see which agents have a tool and switch access on or off. The link shows the count when anyone is assigned.
- Agents can report how long a tool connection took, including request counts, rate limits and retry waits where available. Google Workspace Audit and Detection also report pages, records, time and completeness for each part of an OAuth grant search.
- Google Workspace Audit and Detection can check managed Chrome profiles, browser versions, pending updates, installed extensions and ChromeOS devices. Detection also watches for Chrome password breaches and reuse, suspicious launches, unsafe site visits and malware transfers.
- Google Workspace Audit reads policies visible to delegated admins. Both tools check which account signed in, distinguish failed requests from an expired sign-in and show gaps in report access. Reconnect for account identification and Chrome inventory.
- Connect **Google Drive**, **Google Docs**, **Gmail** and **Google Calendar** with your own Google Client ID. These tools let agents work with files, mail and events in the account you choose.
- **GitHub Audit** lists deployment environments, protection rules and reviewers. See Actions secret and variable names, dates and repository access across the organisation, individual repositories and environments. The inventory omits values. Existing Audit Apps need additional read permissions for these inventories.
- **Kandji Detection** finds what should not be on your Macs: startup items, apps, system extensions, app permissions and local accounts across the fleet, with what is odd, new or on few Macs first, plus what Iru EDR and Vulnerability Management found.
- Kandji Detection wakes its agents for malware not quarantined, malicious behavior not blocked and odd startup items no Mac had before. Malware and malicious behavior wake them within minutes, and again when they reach another Mac; startup items come once for the whole fleet, at most once an hour.
- The Kandji tools read what is on your Macs with either set of permissions Iru lists for it, **Prism** or **v2 APIs (Preview) › Prism Categories**, and check-access names both when a token has neither.
- Agents can have any tool read and list everything, past its usual limits, when an answer needs the whole company. Scripts agents write get everything unless they ask for less, and each tool’s skill says how and when. A full read may take up to an hour and does not hold up other calls to the same account.
- Kandji’s fleet-wide reads cover 30,000 records as a rule, up from 6,000.
- **Jamf Pro Detection** looks for what should not be on your Macs: apps, background services and local accounts across the fleet, with what is odd or on one Mac only first, and Macs with their protections off. It says when Jamf Pro is not set to collect something, so an empty list is not taken for nothing there.
- Assets starts with **Key Assets**: those more than one investigation recorded, or that Threats uses. Choose **All Assets** for the rest. A search looks through them all.
- Leave an investigation out of Assets, Threats or both with **Include In** in its context menu. Its case keeps everything, and the windows say how many are left out.
- **Google Cloud Audit** reads how Google Cloud is set up: every role granted and to whom, roles nobody uses, when each service account key was last used, what is public and which policies are set. It signs in with an account of its own, as this takes wider access than Google Cloud Detection has.
- **Google Workspace Audit** reads settings, admins, users, phones and domains with read-only permissions. Settings show the organisational unit name where available.
- **Jamf Pro Containment** locks, restarts or shuts down a Mac, iPhone or iPad, turns Lost Mode on or off for an iPhone or iPad, and turns a Mac’s Remote Management off or on. Each waits for your approval.
- The Kandji tools tell agents what Kandji cannot do, including how to ask you to isolate a Mac in Iru.
- **Microsoft Sentinel** lists the open high-severity incidents its agents are woken for.
- **Proofpoint TAP** reads any window of up to 24 hours in the last seven days, not only the last hour.
- Kandji Detection and GitHub Detection wake their agents once when a source of alerts cannot be read, so silence is not taken for safety.
- Pion’s tools tell agents what each service cannot show or leaves out, such as data a key may not read or a list that stopped at its limit, so they do not report “nothing found” for what they could not see.
- **Kandji Containment** locks or shuts down a device, turns Lost Mode on or off for an iPhone or iPad, and turns a Mac's Remote Management off or on. Each waits for your approval.
- **Kandji Audit** also shows Macs with System Integrity Protection, secure boot, Gatekeeper or the firewall off, app permissions, local accounts and vulnerabilities.
- Kandji Audit shows each Mac’s XProtect version, which Macs are behind the newest on your fleet, and which report nothing at all. It also reads any category Kandji keeps in full, such as screen saver settings, FileVault, certificates, installed profiles and hardware, and names the Macs missing from it. Tick the new permissions on its API token; check-access says which.
- The Kandji tools also give what an audit asks for and they used to leave out: what each change in the audit log was, who released a file from quarantine, how Iru EDR is set on each device, which devices are pending, why a command failed, and devices still assigned to someone archived.

### Changed

- Gmail, Google Calendar, Google Docs and Google Drive now appear in alphabetical order without the **Experimental** badge.
- Reopening a tool page within a minute reuses its list of tools. The list stays visible during the next refresh.
- Google Workspace Detection skips repeat authorisations when the same user grants the same app unchanged or narrower access. New sensitive grants, wider access and grants after revocation still wake agents. The full history remains available on request.
- Click an agent in **Assigned To** or **Alerts** on a tool’s page to open its profile. Only × removes the assignment.
- GitHub Detection and Audit ask GitHub to omit leaked values from secret scanning alerts, including background and access checks.
- Google Workspace’s settings, domains and list of every phone, and Google Cloud’s public resources, organisation policies and findings summary, are now in the new Audit tools. Add those to keep them. Google Workspace Detection no longer asks for the organisation’s settings.
- The Google tools’ Setup Steps and guides now use two Google Cloud projects, one for the tools that read and one for the Containment tools, and say which accounts to make for all six. Accounts you already added keep working.
- The Kandji tool is now three, Detection, Audit and Containment, each with an API token of its own. Blueprint compliance and the list of admins are in Kandji Audit.
- The Jamf Pro tools are now **Jamf Pro Audit** and **Self-Hosted Jamf Pro Audit**, and also list the local accounts across your Macs. Accounts you already added keep working. Add Jamf Pro Detection with an API client of its own.
- A tool connection that needs signing in again now says to reconnect it in Tools.

### Fixed

- Exporting an agent or group whose name has a slash now works, and the export is named without characters Windows doesn't allow in file names, such as a colon.
- Kandji, GitHub and Google Workspace Detection count unreadable or incomplete feeds separately from new alerts. Agents receive the feed names and check time. These tools and Google Cloud Detection remember reported gaps across restarts until the feeds recover.
- When Google Cloud Logging repeatedly returns HTTP 500, Audit, Detection and the alert watch retry smaller groups of projects. They keep results from readable projects and report any gaps.
- You can delete the browser you’re viewing without switching away first.
- Agents skip fallback profiles that cannot confirm sign-in and announce a switch only once the new harness is ready. If no fallback is available, they wait for usage to reset.
- Google Cloud Detection reports incomplete checks separately from new alerts. The watch, `security-events` and `audit-logs` retry smaller groups of resources when Google says a search spans too many log buckets or views.
- Google Workspace Audit retries organisation settings requests when Cloud Identity rejects an optional parameter. If the request still fails, the tool reports Google’s error status and any field problem.
- Setup Steps for Google, Microsoft, Okta and Cloudflare show only the bundle ID or redirect URI for your copy of Pion.
- Google Workspace and Google Cloud now renew access during long reads. If a token expires between pages, the tool retries that page once.
- Kandji Detection now offers only its five Prism categories and directs other requests to Kandji Audit. Setup Steps separate optional add-ons, and access checks name the token to edit.
- Proofpoint TAP no longer misses threats raised while your Mac slept or Pion was closed for more than an hour, up to the seven days Proofpoint keeps, and wakes agents once for mail found to be a threat long after it was delivered.
- Microsoft Sentinel wakes agents for an incident raised to High after it was made, and no longer for one already closed.
- GitHub’s `security-alerts` reads up to 1,000 alerts of each kind instead of 100, and says how many it did not show.
- Splunk and Sumo Logic searches, and lists of Wiz and Sentry issues, say when more matched than they show.
- GitHub’s audit log and workflow runs, Sentry’s projects, NVD’s CVEs, urlscan searches, and Grafana’s dashboards and annotations also say when there are more than they show.
- After you approve a call or close its popover, pressing Return no longer reaches that popover. It could stop a message being sent and say “This approval was already decided.”, or approve a call you had closed without deciding.

## [0.22.0] - 2026-12-14

### Added

- An agent can withdraw a call it is still waiting for you to approve, such as one it no longer needs; it leaves Approvals, and the Investigation's audit log says it withdrew it.
- Ask… in the Threats and Assets toolbars: pick a record on the selected threat or asset and message the agent who recorded it, in your direct conversation with them, with the record attached as an annotation.
- Threats in an Investigation's toolbar shows the threats it recorded a part of, over its conversation, as in Window › Threats. It is dimmed while the Investigation has none.
- GitGuardian and Tracebit in Settings › Tools: their own MCP servers, signed in through the browser. Choose GitGuardian's US or EU region, or give your Tracebit tenant.

### Changed

- Window › Threats draws the threats as a flow from their entry points to their targets: each link a band as wide as the threats through it, coloured by the worst. Point at an asset to light the threats through it; click it to list only those.
- Tables in messages look as they do in Noodle, with a line between rows and long cells wrapping to three lines.
- Signing in to an MCP server that has no client registration now also works when the server refuses Pion's published client details but takes any client ID: Pion checks this before the browser opens and signs in with its own name as the client ID.

### Fixed

- A long evidence title in the case record no longer comes out cut short with an empty line after it at some panel widths.
- Add Annotation (⇧⌘A) works on text selected in a table, as it does in the rest of a message.

## [0.21.0] - 2026-12-12

### Added

- The Second Key, a fictional investigation that follows an overnight spike in AI usage from a retired demo to an exposed customer key.
- Click Access needs review in Threats to edit a suggested message and send it to the investigation that recorded the missing access details.
- Threats matches the access each step grants to the access the next step requires. Leads can rate the impact of reading, changing or administering the same asset separately. Older routes are flagged for review.
- All agents can search read-only summaries of Assets and Threats across Investigations, including which records belong to each asset and which links make up a route.
- Window › Threats ranks scenarios by likelihood and business impact, shows confidence and outstanding assumptions for each step, and flags older links for review. Agents propose target ratings for the lead to decide. Block First checks alternative routes and estimates the risk reduction.
- Assets and Threats join matching identifiers across Investigations. Agents can record links and propose controls for your approval. A blocked link reopens only with fresh direct evidence.
- The Library has Pion's Setup and User Guides, under Guides: added to an Investigation, its agents can read what each tool needs, such as the role or permission to ask an administrator for.
- incident.io in Add Tools: its MCP server, signed in to in the browser as the person who adds it, for incidents, alerts, on-call and status pages.
- Approvals list an agent's calls to the same tool together and show the first five, with Show More for the rest. Click one to see the call; there, the ⋯ menu beside Decline and Approve decides all of an agent's calls to that tool at once, or every waiting call, and can also keep approving an agent's calls to that tool for 15 minutes, an hour, four hours or the rest of the day, until you stop it from the same menu or quit Pion; each of those calls runs at once and goes into the Investigation's audit log as approved by you, with the agent's reason.

### Changed

- The Second Key and Computer analysis scenarios use the frosted window’s Dither effect behind their terminals.
- Square tool icons in the sidebar now have the same rounded corners as on tool pages.
- High risk and severity now show three orange bars across Threats, Assets and Investigations. Hover over the bars to see the rating.
- Click the link under Block First to see the affected threats and jump to the link in the graph and its evidence. Back restores your previous view.
- The Threats toolbar lets you filter by status and impact and search by asset name, Investigation title or reference.
- File › Export… now lets you search for agents and groups, then choose a folder. A group moves with its messages and all its agents. File › Import… brings them in on another Mac.
- The Audit Log shows the first three lines of a long entry, with Show More for the rest. View › Audit Log hides kinds of entry, such as approvals, from every Investigation's log until you show them again.
- Searching for agents, tools, computers, browsers or Library items to add looks in their names and descriptions and finds every word you type in any order.
- Tasks and approvals show an agent's Markdown as plain text.
- With a lead, an agent named by its full name without the @, as picking it after typing @ writes it, hears your message with the lead too, and the other agents now wait five seconds rather than three.
- An agent running in Claude Code adds no Claude attribution to its commits or pull requests: no Co-Authored-By line, pull request text or session link.
- An archived agent's or group's picture in Settings stays gray but now opens its profile, with Unarchive and Delete, which asks first.

### Fixed

- Built-in computers now use `pion-computer` as the hostname in the terminal prompt.
- The Threats summary keeps the same margins as Assets in small windows, with all four counts and the Block First button visible.
- Wide Threats graphs scroll horizontally so asset cards stay readable and arrows have room between columns.
- In the case record, evidence IDs, link IDs and asset icons stay aligned with the first line when text wraps.
- Arrowheads in Threats follow the curve as it reaches each asset, including on steep links.
- Assets and Threats keep services separate when they share only an IP address. Existing Investigations keep their addresses and links.
- The Threats summary stays at the top of the window when a search or filter finds no matches.
- Agents get a reminder naming the updated tool skills to reread, even when their descriptions stay the same.
- Connecting Vercel, or another MCP service that accepts only approved apps, works in a branded Pion build such as Pion Isometric, rather than failing with HTTP 400.
- An evidence item's chevron stays beside its title when you open it, rather than sliding down the item.

## [0.20.0] - 2026-12-10

### Added

- An agent named in a message, with @ or by its full name, shows in the accent colour, and clicking the name opens the agent's profile.
- Browsers, run by Pion itself: File › New Browser makes one, and each is its own WebKit profile, with its own sign-ins, history, bookmarks and downloads, shown in the sidebar where you can browse in it. Assign one to an agent under Browsers when editing the agent, and the agent can open pages, read them, fill forms and take screenshots in it, and nowhere else.
- Agents can ask to remove an entity recorded in error or superseded, such as an unnamed service once its name is known. The removal waits under Approvals until you approve it, then takes the entity out of the Case inspector, Assets and what agents read; the Audit Log keeps it, and recording it again brings it back.
- GitHub Audit, a third GitHub tool with its own read-only GitHub App: agents review how the organisation is set up, list its repositories, see their GitHub Actions runs with the step a failed job stopped at and the errors it reported, read every check and status on a commit, and read security alerts for one repository. With your approval they get a token to clone the code of the repositories the App is installed on and analyse it.

### Changed

- GitHub's check-access, setup steps and agent guidance name the least role each part needs, such as security manager for alerts and repositories, instead of asking for an organisation owner for everything.
- File › Export Agents… packs the agents chosen into one `.noodleexport`, and File › Import Agents… brings in all of them; `.noodlebot` bundles can no longer be imported.
- GitHub Detection now reads only what an investigation needs: the audit log, people, teams and security alerts. Organisation settings, two-factor gaps, App installations, webhooks, repository security, deploy keys, fine-grained tokens, Actions settings and SAML authorizations moved to GitHub Audit; add it to keep them. Detection's App needs fewer permissions, and check-access says which it holds beyond them.

### Fixed

- The @ menu in the message field shows each agent's own mark, as everywhere else in the app, rather than a coloured picture from Noodle.
- Bold, italic, code and links in a table's cells and headings show as they do in the rest of a message, rather than as the Markdown that wrote them.

## [0.19.0] - 2026-12-08

### Added

- Window › Assets: every host, identity and service the Investigations recorded, gathered across them, with the severity of the open Investigations each is in, how many findings name it and when it was last seen; select one to see each Investigation it came up in with those findings and their evidence. Filter by kind, open or any Investigation, severity and when last seen, sort, and search by name or Investigation.
- Read-only tools for gathering SOC 2 and ISO 27001 evidence: Jira, Linear Audit and ServiceNow for change, incident and access tickets with their approvals and history; Confluence and Notion Audit for policies, their owners and when each was last reviewed; GitLab and Bitbucket for branch protection, unapproved merges, members and two-factor; Jamf Pro and Kandji for each Mac's encryption, OS version and last check-in; Vanta and Drata for controls, failing tests and people; Datadog Audit for monitors, the audit trail and log retention; PagerDuty and Opsgenie for incident timelines and on-call; and 1Password for sign-in attempts and admin changes. Each lists the least access it needs, links the page where you grant it, and can check that access.
- File › Export Agents… and Import Agent…, as in Noodle: exporting packs agents to move to another Mac and archives them here, and importing brings one in under its own ID, with its memory and its conversation.
- The SOC 2 and ISO 27001 Library items include an evidence questionnaire covering every Trust Services criterion, every ISO 27001 clause and every Annex A control. Each entry gives the questions to ask, the typical evidence, who to ask and which tools can collect it. The questionnaires also give the common pitfalls, how recent evidence must be, and sample sizes. Their report templates add a list of requests to owners and a column for evidence that counts toward both frameworks.
- A Cyber Essentials Readiness item in the Library, following the UK's Cyber Essentials requirements v3.3 (April 2026). It checks the scope and every requirement of the five technical controls, says who to ask and which tools can check each one, and lists the common reasons for failing and what a Cyber Essentials Plus assessor tests.
- SecurityContext in Settings › Tools, with nothing to set up: agents read the security context of open-source repositories, packages, libraries, NVD products and CVEs, and search them, through ProjectDiscovery's free MCP server.

### Changed

- Findings in the Case inspector are easier to read: more space between lines and around each card, softer claim text, and the recorder and evidence quieter.
- View › Background chooses the window's tint: Blue, as before, or Black, each keeping the window dark whatever the Mac's appearance, or None, which follows the Mac. A tint turned off before is None.
- View › Background's Glyphs effect is now Dither: drifting clouds drawn in fine dots, as a one-bit picture is, with a soft band sweeping across them. It is the background a new window starts with, and the one Glyphs becomes if it was chosen.
- Agent and group pictures are quieter: each chess piece is now a simple shape (the pawn a sphere, the knight an L, the bishop a diamond, the rook a cube, the queen a pyramid, the king a cone) on a faint, see-through disc of Pion's blue.

### Fixed

- Switching the Mac between light and dark while the app is open redraws the conversation in the new appearance, rather than leaving white text on a light window.
- Dragging an attachment out of a conversation no longer fails with “couldn't be saved in the folder NoodleAttachmentDrag…”.
- Agents no longer wait about two seconds each time they run python3, git or another of macOS's developer tools from /usr/bin.

## [0.18.0] - 2026-12-05

### Added

- Local Models offers Qwen4 35B-A3B and its OpenUncensored and OBLITERATED editions for text and tool calls on Macs with at least 48 GB of memory.

- Launch a separate local Pion instance with its own data alongside Pion Dev.

### Changed

- In Harness settings, the Profiles link shows how many additional profiles you’ve configured for each harness.
- The sidebar shows tasks waiting on you by default.
- Built-in computers use independently released Ubuntu images, so image updates no longer require a Pion app release.

### Fixed

- Fixed a package conflict that prevented the Mac app from building with built-in computers.
- The Library picker shows separators only between items, including when the list is filtered.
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

## [0.17.0] - 2026-12-03

### Added

- A Computer analysis scenario with an assigned lab computer, plain-text analysis output and three screenshot views, without starting a real computer.

- Choose **Library** when creating or editing an investigation to combine bundled compliance, security review, post-quantum readiness and containment guides with report templates. Search or use the Category menu, with Selected and All Categories separated from the individual categories, and switches to add and remove items. Category labels use the theme’s primary text color, and selected names align with the Library title. Selected guides are shared with the team as read-only folders and stay current with Pion updates.

- Approve temporary credentials as a fallback when an adapter cannot complete an investigation, across detection, audit and containment tools. Supported sign-ins use fresh expiring grants; Grafana, Splunk and Vercel can also create expiring tokens. Agents receive a private credential file with its format, field layout and expiry.

- Discover EC2 fleets with DNS names and all network-interface addresses, and other AWS resource types with their recorded AWS Config details. Google Cloud resource discovery retains full resource properties; Google Cloud and Azure support resumable inventory pages, and nested query results retain their details.

### Changed

- Make Pion’s built-in Linux computers and SSH connections prominent in the README, with setup steps and a dedicated Computers section.
- Refresh README screenshots and highlight alert-driven investigations, approved containment, computers and AI choices.

### Fixed

- Agents see each investigation's folders and Library items in separate sections, with its conversation identity and the description for each assignment.

- Provider guides explain approved temporary access, optional token-creation permissions, account and scope limits, and which adapter safeguards do not apply to direct calls.

- AWS resource discovery accepts empty responses when AWS omits an optional list, and reports unavailable configuration details without treating the response as malformed.

## [0.16.0] - 2026-12-03

### Added

- Create a computer from the sidebar’s **+** or the **File** menu, then select it in the sidebar to open its detail view.

- Choose computers for each agent in its **Computers** tab. The agent can list its assigned computers and download evidence files to its workspace.

- Open **Window › Tasks** to browse, search and follow up on your agents’ tasks.

- The member picker shows each agent’s public description below its name, with its location beside the name when available.

- Adapter failures are recorded in the system log, with the operation and failure category. Google Workspace audit watch failures also identify the affected feed.

- Right-click a tool in the Mac sidebar to edit or remove its connection.

- Devin is a harness, off until turned on in **Settings › Harness**, leaving out the plugins and MCP servers added to the Devin account, with its self-updates turned off.
- **Settings › Harness** shows the GitHub account Copilot is signed in to.
- Old agent sessions are cleaned up: once a day, Pion deletes the Claude Code, Codex, Grok Build, FX, OpenCode and Devin sessions an agent has not used for a week, keeping the one it is in, and gives the space back to the disk; sessions left behind by a harness the agent used before go too. Codex, OpenCode and Devin delete their own, started briefly when nothing is running; Codex history they cannot delete goes once untouched for a week. The Usage window's Disk measure has **Clean Up Sessions** to do it now.
- The daily cleanup also deletes the temporary files an agent's harness and the agent itself leave behind, once nothing has touched them for a week.

### Changed

- AWS Detection watches every account covered by its sign-in. AWS, Azure and Google Cloud connections limit how many requests run at once.

- Claude Code agents no longer sync the skills and plugins enabled on the claude.ai account, which are for the person's own Claude sessions and include browser and computer skills for tools an agent does not have, and the copies already in each agent are removed.
- Codex agents no longer download OpenAI's plugin catalog or the plugins installed on the ChatGPT account, which are made for ChatGPT and which no agent used, and the copies already in each agent, tens of megabytes apiece, are removed.

### Fixed

- API connections requiring browser sign-in stay disconnected until sign-in completes.

## [0.15.0] - 2026-11-26

### Added

- GitHub: two tools, each signing in with a code through a private GitHub App of its own that the organisation registers, with no client secret. **GitHub Detection**, formerly GitHub, keeps the audit log, people, teams and security alerts and its watch, and adds audit reads: the organisation's security settings and code security configurations, members and outside collaborators without two-factor authentication, other GitHub Apps installed, riskiest first, webhooks, each repository's secret scanning, push protection and default branch rules, deploy keys, fine-grained personal access tokens and requests, Actions settings and self-hosted runners, and SAML credential authorizations; its App holds only read permissions, closing the write access the old `security_events` scope carried. **GitHub Containment** removes members and outside collaborators, blocks users, demotes owners, takes people off teams, cancels invitations, revokes fine-grained tokens and SAML authorizations, deletes deploy keys, disables webhooks and Actions, cancels workflow runs, and reports leaked GitHub tokens to GitHub without signing in, never keeping the token. Each action waits for approval, and Pion records what undoing it takes first, such as a member's role or an outside collaborator's repositories, which its undo operations act from. Connect GitHub again with a GitHub App, as the new GitHub guide explains.
- Splunk, Elastic, Grafana Cloud, Self-Hosted Grafana, Sumo Logic, Tenable, Wiz, Proofpoint TAP, AbuseIPDB, Censys, CrowdSec CTI, GreyNoise, Have I Been Pwned, AlienVault OTX, Shodan, urlscan.io and VirusTotal have `check-access`: it tries the tool's key or token once for each part the tool reads and says on a line each whether it works, with the account, roles, plan and quota left where the service reports them, or exactly what to change. Most read the key's own account and spend no lookup; AbuseIPDB's and VirusTotal's spend one, as those services offer no other read. The Setup Guide has a chapter for each, and one, Threat intelligence lookups, for the nine lookup services: the access each asks for and why, the least to give it, plan limits and caveats.
- GitHub Copilot is a harness, off until turned on in **Settings › Harness**, with its usage reports to GitHub and its self-updates turned off.

### Changed

- Detection tools are held to reading wherever their access could change something. **AWS Detection** and **AWS Containment** each sign in as an IAM Identity Center user of their own, holding only that tool's permission set, as Identity Center gives a sign-in keys for every permission set its user holds; each `check-access` lists the roles its sign-in may take and warns, naming them, of any besides its own. **Grafana Cloud** and **Self-Hosted Grafana** refuse SQL holding, anywhere outside quoted text, a word that changes data or rights, such as a `WITH` that deletes or `SELECT … INTO`, or any comment; InfluxQL with `INTO`, `DROP` and the like; Flux calling `to()` or importing a package that could write or send; and queries over data sources of a kind Pion cannot check. Their Setup Steps ask for read-only database users behind each data source, the real guard. **Splunk** refuses `summaryindex`, `runshellscript`, DB Connect's `dbxquery`, `dbxoutput` and `dbxlookup`, `map`, `savedsearch`, `fit` and every macro, and its `check-access` warns of any capability that writes, such as `run_collect`, `run_custom_command` or an `edit_` one. **Duo Detection** no longer reads global settings, as Duo gives them only with the right to change them: untick **Grant settings** on its Admin API application. **Sumo Logic**'s role needs only **Create Access Keys**, never **Manage Access Keys**, which manages every user's keys, with its key scoped to **Run Log Search** and its search filter limiting the logs, and it refuses a query with the `save` operator, which writes a lookup table. **Google Cloud Detection** keeps the narrowest scopes Cloud Asset Inventory and Security Command Center offer, as neither accepts Google Cloud's read-only one, and its Setup Steps and `check-access` say plainly that only the account's viewer roles keep it to reading. The AWS, Google Cloud, Grafana, Splunk, Duo and Sumo Logic guides explain each.
- Agents' harnesses run with their usage and error reports to Anthropic, OpenAI, xAI and Meta turned off, using each one's own setting and the standard DO_NOT_TRACK.

### Fixed

- Signing in to MCP services that accept only apps they approved, such as Vercel, no longer fails with HTTP 400: Pion receives the sign-in on this Mac, on a random port it listens on only until the sign-in ends.

## [0.14.0] - 2026-11-25

### Added

- **Help › Setup Guide** and **Help › User Guide** open PDF guides published with each release, also linked from the download page: the Setup Guide for whoever prepares Pion's accounts and access, with a chapter for each service that needs the most setting up, and the User Guide for the people using Pion. Both grow as the documentation does.
- Hunt.io: two new tools, each with a key of its own. **Hunt.io Detection** looks attacker infrastructure up in Hunt.io: whether an IPv4 address hosts known malware or C2, is named in threat reports, is a TOR exit node or VPN and which threat actor it is linked to, then its network and the services Hunt.io saw on it; a domain's DNS, WHOIS and subdomains; a certificate by its SHA-256 fingerprint; the IOC Hunter reports that name an IP address, network or host, or the file hashes reported for an actor or malware family; a summary of an open directory AttackCapture indexed, never its files; and threat actors by name, alias or country. It only reads, never scans, submits or downloads anything, and says plainly when the organisation's monthly quota runs low or out; `check-access` shows the plan and the quota left. **Hunt.io** connects to Hunt.io's own MCP server with a dedicated MCP key, as its sign-in would need a client secret from Hunt.io. Hunt.io has no free plan, only paid plans from Researcher up and a 2-week trial. The new Hunt.io guide explains the access each tool asks for.

### Changed

- The welcome stamps PION on the screen letter by letter, in the blue lettering of Pion's artwork, each letter landing with a jolt, before the steps to get started appear.
- A new Pion starts with the Grid background moving behind its window; View › Background still turns it off. A background picked before is kept.

### Fixed

- A watched account with nothing new no longer reads all the way back to when watching started on every check, which in a large Google Cloud organisation cut the audit logs short and woke its agents again and again for nothing. Each check now reads back from the last one that found nothing new.

## [0.13.0] - 2026-11-25

### Added

- Duo: two new tools on Duo's Admin API. **Duo Detection** reads one account: the authentication log by user, result, reason, factor, application and time, with where each attempt came from and the device that approved it; what administrators changed; the SMS and calls Duo sent; one user's status, phones, hardware tokens, security keys and bypass codes (counted, never shown); and, for an audit, users led by those in bypass status, unenrolled or locked out, administrators without a hardware token or security key, applications led by Admin API applications that can change Duo, phones led by jailbroken, unencrypted or unlocked ones, policies led by SMS or phone calls allowed, new users let in without a second factor and networks that skip Duo, bypass codes that never expire, and global settings; its alert watch wakes agents for fraud users report, attempts denied from anonymous networks or restricted locations, bypass codes made, users set to bypass, administrators and Admin API applications added, secret keys viewed, policy and settings changes, and Trust Monitor's events. **Duo Containment** disables or restores a user, takes them out of bypass status, deletes their bypass codes, removes a phone, hardware token or security key, and sends enrollment or Duo Mobile activation, each only once you approve it. Duo's Admin API has no OAuth, so each tool uses an Admin API application of its own: its integration key and secret key are kept in Keychain and sign each request, and the secret key is never sent. Duo can't end sessions in the applications it protects, so no tool claims to. The new Duo guide explains the permissions each tool asks for.
- Vercel: three new tools. **Vercel Detection** reads one team: recent deployments with who made each and how, a deployment's build log, the team's Activity Log, what the Vercel Firewall did and the attacks it detected, and, for an audit, members and roles, the member's own access tokens, integrations, each project's deployment protection, bypass secrets (counted, never shown) and Git fork protection, environment variable names and targets (never values, flagged when not Sensitive or given to preview or development), domains with their DNS records, and firewall rules; its alert watch wakes agents for high-risk Activity Log changes, such as tokens made, roles changed, protection or the firewall loosened and environment variables pulled, and for attacks. **Vercel Containment** turns Attack Challenge Mode on or off, blocks an IP address, network or country with a firewall rule and removes only the rules it made, turns on deployment protection, removes a team member and rolls production back, each only once you approve it. **Vercel** connects to Vercel's own MCP server. Vercel's tokens can't be narrowed, so each tool's Setup Steps make a team member of its own: Viewer for Detection, Member for Containment, and Owner only if agents should remove members. Vercel's Enterprise Audit Log has no API, so Pion reads the Activity Log, and Vercel can't revoke another member's token through its API, so Containment removes the member instead. The new Vercel guide explains the access each tool asks for.
- Google Workspace Detection's `all-devices` lists every phone and tablet in the domain: who owns each, its model, OS and status, when it first and last synced, whether Google finds it compromised and its resource ID, approved ones first and longest unsynced first, with counts of those approved but not synced for months, blocked, pending and compromised, so an audit finds a phone sold or lost long ago but still approved. Google Workspace Detection's `user-devices` now shows any compromise status Google gives other than "No compromise detected", as `all-devices` does. Agents can ask for one owner's, one status, or only those not synced for a number of days. It uses the read access to mobile devices the tool already has, so nothing changes in its setup.
- Google Workspace Detection's `policy-settings` reads the organisation's current settings for each organisational unit and group, saying plainly whether 2-step verification is enforced and with which methods, less secure apps, session length, the password policy, account recovery, Drive sharing outside and its default link sharing, mail forwarding, outside Chat and Meet, and app access, listing every other setting as Google gives it and which of these Google did not list. Google lets only a super admin read them, so with the least-access role it says so and agents ask for the Admin console pages instead. It reads through the Cloud Identity API, which the setup now enables, with one new read-only scope, `cloud-identity.policies.readonly`, added under Data Access: sign Google Workspace Detection in again. `check-access` tries it.
- Okta Detection reads how the org is set up, for an audit. `sign-on-policies` lists the global session and authentication policies with every rule: whom it reaches by group, user and network zone, whether MFA or a phishing-resistant factor is required, and how long sessions and re-authentication last, led by gaps such as a password alone letting people in, sessions that never end or survive closing the browser, or rules that apply from any network. `mfa-policies` lists the authenticators and the enrollment policies, led by SMS, voice call or a security question allowed and policies that require nothing beyond a password and email. `password-policies` lists length, complexity, age, lockout and recovery, led by short or common passwords, no lockout and recovery or reset by SMS or a security question. The Read-Only Administrator already views them; the tool now asks for three more read-only scopes, `okta.policies.read`, `okta.authenticators.read` and `okta.networkZones.read`: grant them on the Okta app's Okta API Scopes tab and sign Okta Detection in again. `check-access` tries them.
- Microsoft Entra ID Detection reads how the tenant is set up, for an audit. `conditional-access` lists every Conditional Access policy with whom it includes and excludes, its apps, conditions and controls, led by whether MFA is required of all users and of each privileged role, whether legacy authentication is blocked, which policies only report, whom enforcing policies exclude, broad trusted locations and whether security defaults are on. `auth-methods-policy` lists which sign-in methods are on for whom, such as SMS, email codes and passkeys, with the registration campaign, how far the move from the legacy MFA settings has gone, and security defaults. Global Reader already reads them; the tool now asks for one more read-only permission, `Policy.Read.All`: add it to the app, grant admin consent and sign Microsoft Entra ID Detection in again. `check-access` tries them.
- Cloudflare Detection reads how zones are set up, for an audit. `zone-settings` reads, for one zone or every zone the token sees, the SSL/TLS mode, minimum TLS version, Always Use HTTPS, Automatic HTTPS Rewrites, HSTS, TLS 1.3, DNSSEC, Opportunistic Encryption, Security Level, Browser Integrity Check and the WAF managed rulesets deployed at the zone, led by weak settings: SSL/TLS Off or Flexible, a minimum TLS below 1.2, HTTPS not enforced, DNSSEC off or not yet in force, and paused zones. `dns-exposure` groups a zone's records that point outside it by the provider the target shows, such as Heroku, GitHub Pages, S3, Azure, Netlify, Vercel, Shopify or Zendesk, for you to confirm each is still in use, led by CNAMEs whose target doesn't resolve, marked possible takeover only at providers where such names have been claimed by others, CNAMEs to names in the zone no record answers and private addresses in public DNS; it looks the targets up at Cloudflare's own DNS-over-HTTPS resolver, which already holds the zone's records, without the token, at most 40 a run unless asked for up to 100, takes only NXDOMAIN or no address for not resolving, never visits a target, and never says a record can be taken over. The token now needs two more read-only permissions, **Zone › Zone Settings › Read** and **Zone › Zone WAF › Read**: edit Cloudflare Detection's token in the Cloudflare dashboard to add them. Without Zone WAF Read, `zone-settings` reads everything else and says so. `check-access` tries both, and DNSSEC.
- CrowdStrike Falcon Detection reads how Falcon is set up, for an audit. `prevention-policies` lists each platform's prevention policies in the order Falcon applies them, with whether each is enabled, its host groups, how many hosts it reaches and its protections, such as sensor tampering protection, quarantine, the machine learning levels and the exploit and ransomware protections, led by disabled policies, hosts on each platform's default policy or that have not yet applied theirs, and protections turned off in enabled policies. `exclusions` lists machine learning, IOA and sensor visibility exclusions with their pattern, scope, what they are excluded from and who made and changed them, led by those for every host and broad patterns such as a whole drive, any folder or any program. The API client now needs four more Read scopes, **Prevention policies**, **Machine Learning Exclusions**, **IOA Exclusions** and **Sensor Visibility Exclusions**: add them to the Pion Falcon Detection client in Support and resources › API clients and keys, which keeps its ID and secret. `check-access` tries each.

### Changed

- Sentry and Self-Hosted Sentry sign in with a code, in place of an auth token: you register a public API application under your own Sentry account and give its Client ID, then enter the code Pion shows in Sentry and choose the organisation. The sign-in asks only for `event:read` and `org:read`, reaches only that organisation, and renews itself; a refusal names the scope the call takes or says to sign in again. A new `check-access` tries each read and lists the sign-in's scopes. Self-Hosted Sentry needs Sentry 26.2.0 or later and is reached by its host name over https alone. Sentry connections made with a token must be added again. The new Sentry guide explains the access each tool asks for.
- Cloudflare Detection and Cloudflare Containment sign in as an account member of their own through OAuth, at Cloudflare's dashboard with an authorization code and PKCE, through a private OAuth client your account makes for each tool, in place of an API token: Cloudflare Detection asks only for scopes that read, Cloudflare Containment only for those its actions take, and a refusal names the scope the call takes or says the member's role may be what is missing. Their `check-access` tries each read and lists the sign-in's scopes. Cloudflare Detection no longer has `api-tokens`, as no scope only reads API tokens; the audit log still shows tokens made, rolled and deleted. Cloudflare connections made with a token must be added again.
- Each service's Detection and Containment tools now draw on one list of its operations, each naming whether it serves detection, audit or containment, so an Audit tool of its own can later offer its share; until then Detection keeps the audit reads it has, but never one that needs Containment's access, such as Google Workspace's tokens. Every tool offers exactly what it did.
- Markdown attachments open in a window of their own, laid out with headings, lists, tables and code; Preview and Source in its header switch between that and the text as written. Metal shaders open there too, playing or as their source. Both annotate as any other preview.
- Microsoft Azure Detection, Microsoft Azure Containment and Microsoft Sentinel sign in as an admin, in the browser at your tenant's own Microsoft sign-in page with PKCE, through a public client app registration you make for each tool, as Microsoft Entra ID's and Defender XDR's tools do, in place of an app's client secret: there is no secret to make, copy or let expire, and each request acts with the signed-in admin's own rights. The Azure tools ask only for Azure Service Management's `user_impersonation`, so their Setup Steps give the Detection admin only Reader and Security Reader on the subscription and the Containment admin only the Pion Containment custom role; Microsoft Sentinel asks only for the Log Analytics API's `Data.Read`, with an admin who holds Log Analytics Reader or Microsoft Sentinel Reader on the workspace. A refusal says to sign in again or which role the admin lacks, and `check-access` names the app and permission the sign-in asked for; Microsoft Sentinel gains a `check-access` that tries the workspace and its incidents. Each tool now takes the app's Application (client) ID; connections made with a client secret must be added again. The Azure guide is updated, and a new Microsoft Sentinel guide explains the access it asks for.

### Fixed

- AWS Detection and AWS Containment can be added again, and an AWS connection keeps its name and icon instead of showing as Tool: 0.12.0 refused every AWS access portal URL with "on one line". Google Cloud Containment's account that signs in is accepted again too.

## [0.12.0] - 2026-11-25

### Changed

- The ten read-only tools are now named Detection instead of Audit, such as Cloudflare Detection beside Cloudflare Containment, as they watch and read for investigations rather than audit a configuration; their Setup Steps suggest names such as Pion Detection for the token, app or user. A connection you have not renamed shows the new name, and its agents keep calling it as before.
- A bot's held call now says so in its result's `_meta["noodle/approval"]`, as `{ id, state }`, instead of in `structuredContent`, so a script can tell it from a service's answer; no tool can set that key, so a result carrying it never reached the service.

### Fixed

- A held call with a long description or input, such as a script for Cloudflare's own MCP server, scrolls inside its popover, so Approve and Decline stay on screen. A script or other value of several lines shows its first three until you ask for all of it, and is never wrapped or hyphenated, and the sidebar dims what a held call is given after its name.

## [0.11.0] - 2026-11-24

### Added

- Microsoft Defender XDR Containment, a tool of its own beside Microsoft Defender XDR Audit with an OAuth sign-in of its own to the Defender for Endpoint API, as an admin of its own with only the Defender permissions its Setup Steps list: agents can isolate a device, Full or Selective, or release it, restrict it to Microsoft-signed apps or lift that, stop and quarantine a file by its SHA1, run a Quick or Full antivirus scan and collect an investigation package, each only once you approve it, with a comment Defender records, and each saying what recovering from it involves. It refuses a malformed device ID, a device it cannot find, one not onboarded or not active, an action of the same kind or its opposite already pending, any action while not every pending action of the device could be read, and isolating a device whose last observed isolation action isolated it or releasing one whose last action released it, while a state it cannot confirm blocks nothing and is said in the result; every result gives the machine action's ID and where it stands after a short wait, saying plainly that Pending is not done and saying done only once Defender names the device, the action and the scope asked for, and `action-status` reads it again. `device`, `machine-actions`, which lists who asked for what on which device, and `check-access` read without changing anything.
- A guide to both Microsoft Defender XDR tools in `docs/tools/defender.md`: the access each asks for, the least access to set it up with, the licences it needs, what the watch wakes for and what it does not, and their caveats.
- CrowdStrike Falcon Containment, a tool of its own beside CrowdStrike Falcon Audit with an API client of its own, holding only the scopes its Setup Steps list: agents can contain a host or lift containment, block a SHA256 or MD5 (or alert on a domain or IP address) as a custom indicator and remove one it made, kill one process by its PID and name through Real Time Response, and close alerts, each only once you approve it and each saying what recovering from it involves. Containing a host must say in the approval what Falcon's record hints runs on it, Kubernetes workloads or containers, as a hint rather than verified, or that Pion cannot tell, and that every workload on it is cut off. It reads what it acts on whole first and refuses a malformed ID, a host it cannot find, a host already in the state asked for or with the opposite pending, a value Falcon already holds an indicator for, a process that is not the one approved, and Real Time Response on a host whose sensor is offline; afterwards it says done only once Falcon names the same host, indicator or alert as approved, and pending containment is said to be pending. An indicator is done only once Falcon says it made it as approved, on every host and with the expiration asked for; Pion records everything Falcon said it made, and `unblock-ioc` removes one only by its ID, only if that record holds it and Falcon still gives every field as recorded, whatever an indicator's source or description says, and says it is removed only once Falcon plainly holds none. Real Time Response runs only `ps` and `kill`, in a session Pion opens and closes, and after a kill Pion says what `ps` then lists, not that the kill succeeded. `host`, `action-status`, `update-alert-status`, which sets alerts in progress or reopens them, and `check-access`, which sends only reads, are not held.
- A guide to both CrowdStrike Falcon tools in `docs/tools/crowdstrike.md`: the API scopes each needs and must not have, how to set each up, what the watch wakes for and what it does not, and their caveats.
- SentinelOne Containment, a tool of its own beside SentinelOne Audit with a service user and API token of its own, whose custom role holds only the permissions its Setup Steps list: agents can disconnect an endpoint from the network or reconnect it, kill, quarantine, release, remediate or (on Windows) roll back a threat, resolve threats or mark them false positives, block a SHA1 or SHA256 in one site's blocklist and remove an entry it made, and start a scan, each only once you approve it and each saying what recovering from it involves. Every action names only the exact agent or threat IDs approved, never a site, group or query, after reading them through that same filter; it refuses an ID it cannot read whole, an agent or threat already in the state asked for or with the same action pending, rollback off Windows, and a hash any entry already blocks. Afterwards it says done only when SentinelOne says it affected exactly the IDs approved and reading them again shows the result; pending is said to be pending, and anything else is unverified, with the request's details. Pion records a blocklist entry it makes only from a plain answer naming exactly that one entry in that site with no error, marks it changed if reading it back differs, and `unblock-hash` removes one only by its ID, only if that record holds it unchanged and SentinelOne still gives it as recorded, saying removed only once SentinelOne counts exactly that one with no error and then holds none. `agent`, `threat`, `action-status`, `update-threat-status`, which reopens threats or sets a verdict short of false positive, and `check-access`, which sends only reads, are not held.
- A guide to both SentinelOne tools in `docs/tools/sentinelone.md`: the role each needs and must not have, how to set each up, what the watch wakes for and what it does not, and their caveats.
- Cloudflare Containment, a tool of its own beside Cloudflare Audit with an API token of its own holding only **Account Firewall Access Rules › Edit** and **Zero Trust › Edit** (and, to act in one zone, **Firewall Services › Edit** and **Zone › Read**): agents can block an IP address or range, a network by its AS number, or a country at the edge with an IP Access rule for the account or one zone and remove a rule it made, revoke every Access session a person has, block a domain or IP address in Gateway through Pion's own list and a rule that blocks it and remove what it added, and revoke a WARP device registration, each only once you approve it and each saying what recovering from it involves. It reads what it acts on whole first and refuses a malformed value, a target it cannot read whole, one already as asked, and a value any IP Access rule already holds; it says done only once Cloudflare's answer names the same rule or list with the values approved and a read afterwards shows it, and otherwise reports it unverified with the request's details. Pion records the rules and Gateway entries it makes, bound to the connection, account and zone or list, only from a plain answer, and removes only what that record holds and Cloudflare still gives as made: a rule found by its ID across the whole account or zone, a list entry with the description and time Pion added it. A revoked device is given back in the Zero Trust dashboard, as Pion cannot verify who revoked a registration. `access-user`, `device`, `action-status` and `check-access`, which sends only reads and verifies the edit permissions only when the token's own record lists them, are not held. Tightening an Access policy is left out, as putting a block first would renumber the application's other policies.
- A guide to both Cloudflare tools in `docs/tools/cloudflare.md`: the token permissions each needs and must not have, how to set each up, what the watch wakes for and what it does not, and their caveats.
- Help › License opens Pion's licence.

### Changed

- Microsoft Defender XDR is now Microsoft Defender XDR Audit, signed in through an admin's delegated OAuth at the tenant's own authority with a public client app registration and read-only Microsoft Graph permissions, in place of an app's client secret: connect it again as its Setup Steps say. Its alerts and incidents read on across pages and say when more matched than they kept, `alert` and `incident` read one in full with each device's Defender for Endpoint ID and each file's SHA1, `devices` and `device` read Defender for Endpoint's devices from advanced hunting, and `check-access` says what works, what to change and which Defender plans' hunting tables have data. Its alert watch now wakes the agents for high-severity alerts that are not resolved and high-severity incidents still open, each once, late ones included, and says once when it cannot read a feed or the tenant lacks Defender; `security-events` reads what it found.
- SentinelOne is now SentinelOne Audit, whose service user should hold only the Viewer role, and reaches only a console under `sentinelone.net`: `agents` and `agent` read agents with whether they are disconnected from the network, infected and in touch with the console, and an agent's unresolved threats; `threats` and `threat` read threats with their indicators, storyline, every mitigation action and where it stands, notes and timeline; the new `activities`, `activity-types`, `sites`, `groups` and `exclusions` read the activity log, sites, groups and who added each exclusion. Every listing follows SentinelOne's cursor to the end or says where and why it stopped, and an answer carrying any error is never taken as empty. `check-access` reads the token's own user, role, scope and expiry, warns of any role but Viewer, and sends only reads. Its alert watch now wakes the agents for unresolved malicious and suspicious threats, agents newly disconnected from the network, and network disconnects and threat mitigations a person issued, each once, and says once when it cannot read a feed; `security-events` reads what it found. `find-agent` is now `agents`.
- Cloudflare Security is now Cloudflare Audit, whose API token should hold only Read permissions, sent only to `api.cloudflare.com`, and it now covers Zero Trust as well as the edge: the new `zones`, `access-logs`, `access-apps`, `access-app`, `access-users`, `access-user`, `gateway-activity`, `gateway-rules`, `gateway-lists`, `devices` and `tunnels` read zones, Access logins allowed or blocked with their address and country, Access applications with their policies in the order Access evaluates them, users with their sessions and their last device's posture, Gateway's DNS, HTTP and network decisions, Gateway rules and lists, WARP device registrations and Cloudflare Tunnels with their connections; `zone-dns`, `audit-log`, `members` and `api-tokens` read every page or say where and why they stopped, and `firewall-events` says when more matched than it kept. An answer that does not say it succeeded, or carries any error, is never taken as empty, and paging that contradicts itself is never taken as whole. `check-access` verifies the token, warns of any permission that changes things when it can read the token's own record, and says which parts of the account, edge or Zero Trust, the token covers; its Setup Steps now ask for **Zero Trust › Read**, **Account Analytics › Read** and **Cloudflare Tunnel › Read** too, so add them to the token to read Zero Trust. Its alert watch wakes the agents for high-risk changes in the account audit log (API tokens made or rolled, members and roles added, DNS changes on a zone's apex, MX or NS, firewall and Gateway rules turned off or deleted, Access policies changed, WARP devices enrolled or revoked, tunnels made) and bursts of blocked Access logins, each once, and says once when it cannot read a feed; `security-events` reads what it found. Cloudflare Radar is unchanged.
- CrowdStrike Falcon is now CrowdStrike Falcon Audit, whose API client should hold only Read scopes: `hosts` finds hosts by name, address, platform, containment status or group, and `host` reads one with whether its sensor is online and any hint that it runs Kubernetes workloads or containers; `alerts` reads on across pages and says when more matched than it kept, and `alert` reads one with its process tree and hashes; the new `rtr-sessions`, `host-groups` and `container-images` read Real Time Response sessions with every command run, host groups and their members, and assessed container images, each with a Read scope of its own that its Setup Steps list. `check-access` says what works and which scope to add, and sends only reads: it warns when a read shows Real Time Response's write or admin scope, and says other write scopes are not verified, as Falcon offers no way to list them without attempting a change. Its alert watch now wakes the agents for high and critical alerts not closed, Real Time Response sessions opened and hosts newly contained, each once, and says once when it cannot read a feed; `security-events` reads what it found. Falcon's rate limit is waited out as it asks. Falcon retired its incidents API, so incidents are read as their alerts.

### Fixed

- Connecting an MCP server that registers only https sign-in addresses, such as Cloudflare's, no longer fails with HTTP 400: Pion registers through a usenoodle.app page that hands the sign-in back to Pion.

## [0.10.0] - 2026-11-23

### Added

- Agents can list every tool in Pion's catalogue with `messenger --list-tool-catalogue`, each by name and summary with whether it is available, configured, assigned to other agents or assigned to them, naming only the agents with it that they share a conversation with, so they can ask one for help or suggest which tool to turn on for an investigation. It never says whose a connection is, how it is set up or how many there are, never names agents they share no conversation with, and grants nothing.
- Microsoft Entra ID Containment, a tool of its own beside Microsoft Entra ID Audit with an OAuth sign-in of its own, as an admin of its own with only the roles its Setup Steps list: agents can disable or restore a user's sign-in, revoke their sessions, delete their sign-in methods, remove their directory roles, active or eligible in Privileged Identity Management, remove an app's client secret, and confirm a user compromised or dismiss their risk, each only once you approve it, and each saying how it is undone. It acts only on a user given by object ID or full user principal name, never on its own admin or, unless you confirm it, a Global Administrator, active or eligible, directly or through a group, or anyone it cannot tell is not one; reads the user first with `user`; refuses an app's certificate, which Microsoft Graph removes only with proof Pion does not hold, saying where to remove it in the admin center; and every result says what changed step by step, including when only part was made. Its `check-access` reads the admin's roles and says what to add.
- Microsoft Entra ID Audit has an alert watch: it wakes the agents for privileged directory roles granted, made eligible or activated, secrets or certificates added to apps, admin consent and consent to high-privilege permissions, federation and domains changed, Conditional Access policies and named locations changed or deleted, sign-in methods changed by an admin, and users and sign-ins Identity Protection rates at high risk. Its note carries only counts and times; `security-events` reads what it found, and says when Identity Protection is off for want of Microsoft Entra ID P2. Its new `check-access` tries each read, names the tenant, the signed-in admin and their roles, and warns of permissions consented beyond what it asks for.
- A guide to both Microsoft Entra ID tools in `docs/tools/entra.md`: the access each asks for, the least access to set it up with, the licences it needs, what the watch wakes for and what it does not, and their caveats.
- Okta Containment, a tool of its own beside Okta Audit with an OAuth sign-in of its own, as an admin of its own with a custom role its Setup Steps list: agents can suspend or restore a user, deactivate one only when told to deprovision them, end their sessions and the OAuth tokens Okta issued them, reset or remove their sign-in factors, expire their password, remove them from groups, and revoke an admin role, their apps' grants or an API token, each only once you approve it, and each saying how it is undone. It acts only on a user given by full ID or login, never on its own admin or, unless you confirm it, a super administrator, and every result says what changed step by step, including when only part was made. Its `check-access` reads the admin's role and says what to add.
- Okta Audit has an alert watch: it wakes the agents for admin roles granted, API tokens made, sign-in factors changed or reset by someone other than their user, policies turned off or changed, admins impersonating users, identity providers and apps added, network zones changed, ThreatInsight threats, suspicious activity users report and org rate limits. Its note carries only counts and times; `security-events` reads what it found. Its new `check-access` tries each read, names the signed-in admin and their roles, and lists the sign-in's scopes.
- A guide to both Okta tools in `docs/tools/okta.md`: the access each asks for, the least access to set it up with, what the watch wakes for and what it does not, and their caveats.
- AWS Containment, a tool of its own beside AWS Audit, signing in through IAM Identity Center with a permission set of its own whose policy its Setup Steps give: agents can turn off an access key, quarantine a user or role with AWS's deny-all policy, end a role's open sessions if you add the optional permission, remove a console password, isolate an instance behind a security group Pion makes, stop, snapshot or protect it, take away its role, block S3 public access for a bucket or the whole account, restart logging, and archive, reopen or close GuardDuty and Security Hub findings. Whatever cuts off or restores access, stops an instance, hides a finding or deletes something waits for your approval; everything Pion changes carries its tag or name, so its undo operations remove only Pion's own, and every result says exactly what changed, including when only part of a change was made. Its `check-access` says which permissions the permission set lacks and warns when it allows far more.
- AWS Audit has an alert watch: it wakes the agents for high and critical GuardDuty and Security Hub findings that are not archived, suppressed or resolved, and for CloudTrail changes that open the way in or hide what follows, such as root activity, console sign-ins without MFA, access keys made, administrator policies granted, role trust opened outside the organisation, logging or detection turned off and buckets, snapshots or security groups opened, in up to ten accounts. Its note carries only counts and times; `security-events` reads what it found, and says what is off, such as GuardDuty with no detector, and what it could not read.
- AWS Audit's new `check-access` tries each thing it reads in an account and says what to add to the permission set, whether GuardDuty, Security Hub, AWS Config, an external access analyzer and a CloudTrail trail are on, whether the role could change anything and which of the organisation's accounts the sign-in does not cover; `regions` lists the regions an account has turned on. Add `iam:SimulatePrincipalPolicy` to the permission set's inline policy, as its Setup Steps now say, for the check of what the role could change.
- A guide to both AWS tools in `docs/tools`: the access each asks for, the least access to set it up with, what the watch wakes for and what it does not, and their caveats.
- AWS Audit investigates deeper: `config-history` shows how a resource's configuration changed in AWS Config, who changed it when Config links a CloudTrail event to the change, and otherwise CloudTrail's writes to the resource in between as candidates, saying plainly when there are none and when Config does not record that resource type; `s3-exposure` says which buckets are public or shared with other accounts and why, from Block Public Access, the bucket policy and whether S3 judges it public, ACLs, object ownership and Access Analyzer, showing the grants it saw apart from access in effect, and calling a bucket public only when every control that could block it was read and off, possibly public or not known otherwise; `identity-center-assignments` says who holds which IAM Identity Center permission set in which account, by name, flagging full administrators; `credential-hygiene` picks out root's MFA and keys, users without MFA and stale keys and passwords; and `inspector-findings` and `macie-findings` list Inspector's critical and high vulnerabilities and Macie's sensitive data findings. Amazon Detective and CloudTrail Lake are not read.
- AWS Audit's `iam-access` says who could make themselves an administrator, through `iam:PassRole` with Lambda, EC2 or CloudFormation, policy versions, attaching or writing policies, trust changes, other users' keys or passwords or assuming an administrator role, judging AWS managed policies and NotAction too, with IAM's policy simulator's answer for each action and what it was asked, and saying when a policy could not be read; and which roles anyone, accounts outside the sign-in's, or an identity provider's tokens for any subject, such as any GitHub repository, could assume. Its `check-access` tries the new reads too. Replace the permission set's inline policy with the one its Setup Steps now give, which adds only reads.
- Google Cloud Containment, a tool of its own beside Google Cloud Audit with a sign-in of its own, the only Google tool that asks for Google Cloud's full scope, limited by a custom role whose permissions its Setup Steps list: agents can disable a service account or one of its keys, remove one member from one IAM role of a project, folder or organisation, keeping every other member, binding and condition and writing only over the policy they read, enforce public access prevention on a bucket, and stop or isolate a VM behind deny-all firewall rules and a network tag named for it, each only once you approve it, as is turning a key back on; and snapshot a VM's disks and read how Compute Engine's work is going. It acts only on what Resource Manager places inside its organisation, folder or project, refuses to remove the account that signs in, which it checks with Google, or the last owner unless told to, says a VM is isolated only once Compute Engine confirms every change, reverts a bucket only while it is still at the metageneration enforcement returned, says exactly what changed and how to undo it, including when only part of a change was made, and its undo operations remove only Pion's own rules and tag. Its `check-access` asks Google which permissions the account holds and which APIs are on, and says what to add. `docs/tools/google-cloud.md` explains its access and limits.
- Microsoft Azure Audit in Settings › Tools › Add Tools, each subscription added with an app registration's client ID and secret and only the Reader and Security Reader roles: agents read its activity log, with each event's caller IP, claims, the permission used and correlation ID, by caller, resource group, resource, resource provider, correlation ID, operation and outcome; Microsoft Defender for Cloud alerts; Resource Graph queries, read on across pages; role assignments, with roles eligible through Privileged Identity Management; and deny assignments. Every result says when it stopped before the end or matched more than it kept, and `check-access` says what works, what role to give for what does not, which Defender plans are on and whether the app could change anything. Its alert watch wakes the agents it is assigned to for open high-severity Defender for Cloud alerts, late ones included, and for activity that opens the way in or hides what follows: powerful roles granted, Key Vault access changed, diagnostic settings, locks or policy assignments deleted, network rules opened to the internet, commands run on VMs, storage opened to public or shared key access, and access elevated by a Global Administrator; `security-events` reads the same for a window. It wakes them once, too, when it cannot read a feed or no Defender plan that raises alerts is on, and when one check finds more than it can hand over, the rest follow in the checks after. A guide in `docs/tools/azure.md` explains the access it needs and its caveats.
- Microsoft Azure Containment, a tool of its own beside Microsoft Azure Audit with an app registration of its own and a custom role its Setup Steps list: agents can remove a role assignment, deallocate a VM, isolate a VM behind deny-all network rules named for it and undo only those, rotate a storage account key, turn off public blob or shared key access, and resolve or dismiss a Defender for Cloud alert, each only once you approve it; and lock a resource against deletion, leaving any lock it did not add, snapshot a disk and reopen an alert. It acts only inside its subscription, and `check-access` reads the app's role and says what to add.

### Changed

- The send button is Noodle's: an outline arrow while there is nothing to send, and a white arrow on the accent colour once there is.
- In Settings › Tools, the line between two connections ends where their status ends, instead of running to the edge.
- Agent and group marks are drawn in two shades of Pion's blue accent in place of white on grey: a deep disc with a light piece on a dark window, a pale disc with the accent's piece on a light one, so the sidebar carries the app's colour, each piece stays easy to tell apart and the marks do not read as buttons.
- The window carries a faint wash of Pion's blue accent over both the Frosted and Solid backgrounds, in place of plain grey; View › Background › Tint turns it off for a plain window.
- The app icon's ivory pawn is shaded gently, lit from crown to base, on its flat blue tile.
- Microsoft Entra ID is now Microsoft Entra ID Audit, and signs in as a Microsoft Entra admin through OAuth, at your tenant's own address with an authorization code and PKCE, through a public client app registration your organisation makes, in place of an app's client secret: it asks only for delegated permissions that read, and its admin needs only Global Reader. Its connections must be added again, with the app's client ID. A tenant of `common`, `organizations` or `consumers`, which stand for any tenant, or of dots alone, is refused when added, and an account whose saved tenant no longer passes is neither signed in, used nor renewed, and sends nothing. Its results say what they covered: every listing reads page after page, following Graph's next link only on graph.microsoft.com, and says when it stopped early or matched more than it kept; an answer that cannot be read is an error, never "nothing found"; `role-holders` lists roles eligible in Privileged Identity Management too; `app-credentials` gives each app's object ID and each credential's keyId; `sign-ins` and `directory-audit` are bounded to the 30 days the logs keep; a refusal says whether the tenant lacks a licence or the app a permission or the admin a role; and a throttled call says how long Microsoft Graph asked to wait.
- Okta Audit and Okta Containment sign in as an Okta admin through OAuth, at your org's own authorization server with an authorization code and PKCE, through a native app your org makes for each tool, in place of an API token: Okta Audit asks only for scopes that read, and a refusal says whether the Okta app lacks a scope, naming it, or the admin's role lacks a permission. Okta connections made with a token must be added again.
- Okta is now Okta Audit. Its results say what they covered: every listing reads page after page, following Okta's next link only on the org's own domain, and says when it stopped early or matched more than it kept; `user-apps` lists every app assigned, hidden ones and those through groups included; `sign-in-events` is bounded to the 90 days Okta keeps, searches by the user or thing acted on too, and says when more matched; and a rate-limited call says when Okta's limit resets.
- AWS Security is now AWS Audit; connections made before keep working.
- AWS Audit's results say what they covered: each names the account and region it read, CloudTrail lookups read every page and also us-east-1, where IAM and console sign-ins are logged, and every lookup says when more matched than it read or kept. CloudTrail events say who acted, root, an IAM user or the role behind an assumed role, from which account and whether MFA was used; GuardDuty and Security Hub findings name their own account and region, leave out archived, suppressed and resolved ones, and GuardDuty's critical band can be asked for alone; open security groups include IPv6; Access Analyzer reads the organisation's or account's external access analyzer; Logs Insights says how many records matched; the credential report says when it was made.

### Fixed

- A tool's Setup Steps no longer run off the screen: the popover grows to most of the screen's height and scrolls past it with Copy and Open in Window kept in view, and the window they open in can be resized, the steps reflowing to its width.
- AWS Audit's `access-key` no longer says a key "belongs to an unknown user, never used" when AWS's answer could not be read, always finds a key's own account first, and sends a temporary key's use to CloudTrail.
- When AWS throttles requests, Pion waits and tries again, as AWS's own tools do, instead of failing the call.
- The credential report keeps user names with commas in their own column.

## [0.9.0] - 2026-11-22

### Added

- Google Workspace Containment in Settings › Tools, a tool of its own beside Google Workspace Audit with a sign-in of its own: agents see whether a user is suspended, an admin or enrolled in 2-step verification, the apps they granted access and their app passwords. Agents can also sign a user out everywhere, revoke an app's access, delete an app password, and suspend or restore a user, each only once you approve it. Its Setup Steps make an admin role with only Users › Read, Suspend users and User Security Management.
- Approvals, as in Noodle: an agent's call to a tool marked destructive, such as suspending a user, waits for you in a new Approvals section at the top of the sidebar, which stays there while anything waits, and in a notification that comes through even with Pion in front. Each shows exactly what will run and the agent's reason; approve or decline it there. The Dock counts it, the agent is told the outcome, and the Investigation's Audit Log records the request and how it was decided.
- A guide to both Google Workspace tools in `docs/tools`: the access each asks for, the least access to set it up with, and their caveats.
- A guide to Google Cloud Audit in `docs/tools`: the access it asks for, the least access to set it up with, what Google's logs and findings cover and for how long, what its alert watch wakes for and what it does not, and how to read what a result could not search.
- A tool's activity says how many requests an agent's call or a check for alerts retried because the service rate limited them or was briefly unavailable, on that call's or check's own line, such as "Checked for alerts: nothing new (2 requests retried)".
- Agents can audit who holds what: AWS Security's new `iam-access` lists each IAM user, with its groups' policies, and each role, full administrators first; GitHub's `people` says which members are owners; and Microsoft Defender XDR's agents are told that who holds which Entra role is in its hunting tables. Microsoft Entra ID gains `role-holders`, each active directory role with its users, groups and apps, Global Administrator first, and `app-permissions`, which apps hold which Microsoft Graph permissions, as themselves or consented for people, flagging those that can change the tenant or make administrators; both need only the permissions its Setup Steps already give. Cloudflare Security's `members` lists everyone in the account with their roles and whether they use 2FA, and CrowdStrike Falcon's `users` everyone who can use the console with their roles, administrators first in both; their Setup Steps add **Account Settings › Read** and **User management: Read**, so add that permission to an existing token or API client to use them. Google Workspace Audit's new `admin-roles` lists the super admins, with who has 2-step verification off, and every admin role with what it allows and who holds it; it asks for read-only access to users and admin roles, so sign the tool in again, and its Setup Steps add **Users › Read** and read access to admin roles to the Pion Audit role.
- Breach scope: agents can work out what an account could reach and what it touched. Google Workspace Audit adds `users` (by search, such as who has 2-step verification off), `user-groups`, `user-devices` and the Gmail, Chat, Meet, Calendar, Takeout, Vault and other audit reports, asking for read-only access to groups and mobile devices too, so sign it in again. Microsoft Entra ID adds `directory-audit`, `app-credentials` (secrets and certificates apps sign in with, flagging those added lately, long-lived or expired) and nested groups in `user-groups`. Okta adds `user-grants`, `admin-roles` and `api-tokens`; the last two need a custom role its Setup Steps describe. Cloudflare Security adds `api-tokens`, needing **Account API Tokens › Read**; GitHub adds `teams`; AWS Security's `iam-access` says who can assume each role; and Microsoft Defender XDR's and Microsoft Sentinel's agents are told which tables hold downloads, file and mailbox access and directory changes.
- Google Workspace investigations: Google Workspace Audit adds `user-timeline` (everything an account did, and admins did to it, newest first), `oauth-apps` (every app granted access in six months, by client ID and scopes, with who granted and revoked it), `app-activity` (what apps pulled through their API calls, and how much) and `group-members` (flagging members outside the domain); `users` adds 2-step verification enforcement, recovery email and phone, flagging a recovery email outside the domain, aliases and guests. Sign it in again for the new access. Its alert watch adds the signs of an account taken over: 2-step verification turned off, recovery details changed, mail forwarded out of the domain, an email monitor or mail route added, backup codes generated or a mailbox dump requested. Google Workspace Containment adds `apps`, every app holding access to any account now.
- Both Google Workspace tools can troubleshoot their setup: `check-access` tries each thing the tool reads and lists what works and, for what does not, exactly what to change, and any refused call says the same: a scope missing from the sign-in, an API turned off in the Google Cloud project, with the link to turn it on, a privilege missing from the admin's role, or a sign-in that expired. Their Setup Steps link each console page and API they name.
- Google Workspace results say when they are incomplete: every audit search and Directory list reads page after page and says when there was more than it read; the timeline, security events, the app inventory and the new IP search keep what they found when one report or account is refused and say which could not be read; and events at different times are no longer merged. Events show their key details first, details nested inside them, such as Gmail's, with what a Gmail event type means, and where their address is. `activity` filters on an event's details, such as who opened one file; `ip-activity` follows one address across every report; `user-timeline` adds Gmail, Calendar, Chat, Meet, Takeout and Vault; `users` lists deleted accounts with the profile ID their history is read by; group members include those of nested groups; Gmail is asked for in a window Google takes; and `check-access` tries the Gmail and Takeout reports too.
- DNS in Settings › Tools, with nothing to set up: agents read any domain's public records and look addresses up backwards, and `email-security` checks whether others can send mail as a domain: where its mail goes, its SPF with the DNS lookups it makes counted, its DMARC policy, its DKIM keys, MTA-STS and TLS reporting, saying what is weak, such as a DMARC policy of none or a missing SPF.
- Google Workspace Audit wakes the agents for a suspicious sign-in that succeeded, not only one Google blocked, and for an admin role given to someone or a privilege added to a role; reads the Groups Enterprise report of member and role changes; and says which app's client acted for a user, and whether it impersonated them. Google Workspace Containment adds `invalidate-backup-codes`, held for your approval, and its agents hand a compromised admin to a super admin and list an account's apps before suspending it.
- Google Workspace Audit watches for an app given domain-wide delegation, which acts as anyone without consent, and for apps trusted, unblocked or exempted from the domain's app controls, and `oauth-apps` lists every app an admin gave domain-wide delegation, as no user's tokens show them. `admin-roles` takes a user and lists the roles they hold directly or through a group.
- Google Workspace Audit adds `link-clicks`: who clicked a link in mail, in the message or in an attachment preview, by the link's address or domain, the message's subject or ID, or the user, newest first, for windows of up to 30 days.
- Google Workspace Audit adds `domains`, every domain and alias the organisation has, with which is primary, which are not verified and when each was added. It asks for one more read-only scope, so a connection made before needs to sign in again for it, and its Setup Steps list the scope to add under Data Access.
- Google Workspace Containment can contain more of an account, each only once you approve it: `reset-password` replaces a stolen password with a random one nobody knows, Pion included, to be changed at the next sign-in; `remove-recovery` clears a recovery email or phone an attacker set, saying what it was; `device-block` stops a phone or tablet syncing, listed with `devices`. Pion never wipes the account from a phone: agents recommend you do it in the Admin console once you have confirmed how the phone is owned and managed, as Google resets company-owned and work-only Android phones and supervised iPhones to factory settings, personal data and all. Its Setup Steps add **Reset password**, **Force password change** and **Mobile Device Management** to the Pion Containment role, and **Users › Update** if agents should remove recovery details, which Google does not split further. It asks for Google's access to act on mobile devices, so a connection made before needs to sign in again, after adding the scope its Setup Steps list under Data Access; until then it says so. `check-access` tries the devices and says what each new action needs without changing anything.
- Google Workspace Audit adds `drive-exposure`, what left through Drive for one user or everyone: downloads, copies and prints by person and file, files shared outside the organisation grouped by domain, files made public or open to anyone with the link, and ownership handed over, each with the file's ID and title; `mail-trace`, who received a message, opened, replied to, forwarded or deleted it, downloaded its attachments or had it reclassified, and who likely still holds it, by an exact Message-ID, sender, recipient or subject for up to 30 days; and `client-activity`, everything one app's client ID did across Drive, Gmail, Calendar, admin actions and its tokens, by the account it acted as and whether it impersonated them. Each says what it could not read or read only in part.
- Google Cloud Audit can troubleshoot its setup: `check-access` tries the audit logs, Data Access logs, Cloud Asset's listing and IAM analysis and Security Command Center's findings once each, and lists what works and, for what does not, exactly what to change: a scope missing from the sign-in, an API turned off in the Google Cloud project, with the link to turn it on, a role the account lacks, Security Command Center not activated, or a sign-in that expired. Every refused call says the same. It also names the Security Command Center services that report findings, saying when Event Threat Detection is not among them, and warns when the account signed in could mute or change findings, without changing anything. `scc-findings` adds `includeMuted`.
- Google Cloud Audit goes deeper with the access it already has: `who-can-impersonate` finds who can act as a service account, minting its tokens, signing as it, attaching it or making it a key, or which service accounts a member can act as; `public-resources` finds what allUsers and allAuthenticatedUsers can reach, by resource type and role; `sa-keys` lists service account keys, flagging user-managed, uploaded and new ones; `asset-history` compares the IAM policies or resources of one type with how they were up to 35 days ago, role by role; `org-policies` lists organisation policies, flagging security constraints loosened, such as key creation allowed or members of any domain, and saying apart which were reset to Google's default and which it could not read; `logging-coverage` says for each project whether data reads, data writes and admin reads are each logged for a service, on, off or unknown, and whom it exempts, never taking a policy it could not read or another project's setting for off, and knowing BigQuery's are always on; `scc-finding` reads one finding in full, with its MITRE ATT&CK tactics, who acted and its source's properties; and `scc-summary` counts findings by category, severity or project. Each says what it read and what it did not, and the agents get recipes for a key made and used, impersonation, secrets read, keys destroyed, firewalls opened, buckets made public, workloads deployed, cryptomining and logging tampered with.
- Google Cloud Audit's alert watch wakes the agents for what opens the way into Google Cloud or hides what follows, even without Security Command Center Premium: it reads the Admin Activity audit logs of the organisation, folder or project and every folder and project under it, which Google always writes for free, for service account keys made or uploaded, owner, editor, token creator and other powerful roles granted, anything granted to everyone, Data Access logging turned off, log sinks, exclusions and buckets changed, workload identity federation set up, security organisation policies loosened, firewall rules opened to the internet, SSH keys or OS Login changed, projects deleted, buckets made public, a new service account granted a role, VMs made with GPUs or in numbers, and encryption keys destroyed or disabled. Takeovers and logging turned off take their turn first, so a burst of anything else cannot crowd them out. `security-events` reads the same for a window, as the wake now says to, first where the watch found what woke the agents, so it reads it back even far down a large organisation while Pion runs, and says what it searched and what it could not; `project` and `resourceNames` narrow its audit log search to those, each only if inside the account's scope, with Security Command Center's findings for the whole scope listed apart. A log view named in `audit-logs` is searched only when its project is inside the account's scope. It needs no new access, and keeps to a few Logging requests a check, reading a large organisation's projects in turn.
- Local Models offers Qwen3.5 122B-A10B for Macs with 96 GB of memory or more, and Qwen3.8 27B Uncensored, with its refusals removed for security and incident response work, from 32 GB.
- An Investigation's lead can bring in agents it already works with in another group or Investigation, and take out those whose part is done, so an Investigation an agent opens no longer stays with that agent alone. The Audit Log records each change in the lead's name. A group's lead can do the same in its group.

### Changed

- Investigations, agents, groups and tools use compact pictures in Noodle’s sidebar rows and icon grid.
- Tools appear as selectable rows alongside investigations, groups and agents in the sidebar. Choose View › Sidebar › As Icons to switch the sidebar to a grid.
- Sidebar tools show their original colours without a tile. Sidebar and Settings icons are sized to the display’s pixels. AWS, NVD, CVE.NOW, Google Workspace and Sentry have higher-resolution artwork.
- A tool's name, description and instructions follow its catalogue entry's current ones until you change them, so tools you have not edited pick up renames and improved defaults. A field you changed has a reset button in its corner that puts the default back.
- Google Workspace is called Google Workspace Audit, and its Setup Steps have you sign in as an admin kept for Pion whose role holds only Reports, never a super admin.
- Google Cloud is called Google Cloud Audit, as it only reads.
- Editing a tool asks how it signs in only for an MCP server you added yourself, as a menu under its own heading; a catalogue tool signs in the one way its service supports, and one that needs no sign-in shows none.
- Google Workspace's app lists rank more risky access: sending mail as the user, changing mail forwarding, filters and delegates, putting messages into a mailbox, Vault, Cloud Identity, documents, spreadsheets and presentations, Apps Script, group settings and the domain's people directory, so a consent-phishing app that sends mail and forwards it ranks with mail readers, well above a calendar app.
- Google Workspace Audit's agents and guide say the mobile report's events include laptops and desktops enrolled through endpoint verification, even though no list of them can be read.
- Google Workspace Audit's alert watch wakes the agents for more of an attack: an admin taking over someone's account by changing its recovery phone, security keys, Advanced Protection or password, or letting a blocked session through; a suspicious session let through a sensitive action, or a passkey removed; a domain mail routing or compliance rule; defences loosened, such as 2-step verification, less secure apps, API access, trusted apps, context-aware access, sessions, password recovery, a new domain or alias, or an admin role made or changed; a Takeout, a Vault export, a retention change or an admin moving an account's data; an app granted access to read or send mail, read files or administer the domain, but not a calendar app or a sign-in with Google; and a harmful app found on a phone. An admin resetting a password takes its turn after sign-ins and takeovers, as some organisations do it every day. The watch reads the admin, account, Takeout and Vault reports whole rather than event by event, so each check sends Google fewer requests, and a busy report is still read event by event so nothing is cut off. It needs no new access.
- Google Workspace Audit's alert watch wakes the agents when a user makes a file public on the web or open to anyone with the link, in turn with exports and apps granted access. `user-timeline` adds Chrome, the data protection rules an account set off, Keep, Looker Studio, Google Cloud, Gemini, admin data actions and Access Transparency; `ip-activity` adds Gmail, for the window's last 30 days, Chrome, rules and Groups Enterprise; and `activity` reads Keep, Gemini and admin data actions too. Gmail events say what every type Google documents means. `security-events` shows an admin change's details first, such as the setting, its old and new values and where it applies, so a password reset or a loosened policy can be judged from its line.
- Google Cloud Audit's Setup Steps ask for Private Logs Viewer, Role Viewer and, for access through groups, Groups Reader in the Admin console, warn against signing in with an account that can change findings, and have you turn on Data Access audit logs for the services that hold sensitive data. Its agents are told that Data Access logs are off by default, how long logs are kept, which Security Command Center tiers detect threats, and that an audit entry's principal and key name the credential used, not who held it. `scc-findings` leaves muted findings out unless asked, and shows each finding's class, its name, who acted and from where for a threat, and its console link. `iam-policies` checks a bare email as a group when no user by it has access, and shows each binding's condition.
- Google Cloud Audit's `audit-logs` finds what a person did while impersonating a service account too, and searches by caller IP, by whether an entry failed, was denied or succeeded, by service and by audit log, and through log views of a bucket your organisation routes audit logs to, named in `logViews`, showing an entry two of them return once. Each entry shows what an IAM change granted or revoked, Data Access logging turned off, a permission denied and the request's and response's key fields, such as the key a request made or a firewall's ranges, and keeps them in the structured result. After a partial read it says to search again up to and including the last time it read, or the whole window when it read nothing. `find-resources` narrows by creation time and location. `check-access` reads every Security Command Center source rather than the first page, asks each organisation source whether the account can change its findings, and says which it asked and which it could not. Its Setup Steps add Logs View Accessor for log views of your own.
- Google Cloud Audit's alert watch reads Security Command Center's findings by when they reached it as well as when they were seen, six hours back rather than one, leaves muted findings out, and reads critical findings before high ones, threats and toxic combinations taking their turn first, so a finding written late or a flood of misconfigurations no longer hides one that counts.
- Local models and image generation run on a newer MLX, with its fixes to Qwen and Gemma tool calls and Qwen's reasoning across turns, and faster prompt reading for Qwen3.5, Qwen3.6 and Qwen3.8.

### Fixed

- Google Workspace Audit's alert checks no longer skip events when one report cannot be read for the moment, or when Google lists an event late: the check fails and the next one reads the same window again, and each check reads six hours back.
- Google Workspace Audit names a group that holds an admin role, with its members, instead of an unexplained ID, and says when a role applies only in one organisational unit or under a condition.
- Google Workspace's group members, a user's groups and devices, admin roles and the app inventory say when they are incomplete, and the app inventory counts only the accounts it could read as checked.
- Google Workspace Containment's `check-access` tries a non-admin's sessions, as the least-access role never covers admins, so a healthy setup no longer looks broken.
- Google Workspace Audit no longer fails its alert checks with "Request rate higher than configured": it sends Google at most 8 requests at once, and a request a tool's service rate limits is tried again after a pause, for up to 30 seconds. A quota that still refuses is shown as rate limiting, not as missing permissions.
- Google Workspace Audit's results no longer pass a partial read off as complete: a report whose later page fails keeps the events already read and says it was read only in part, and why; a report Google answers in many short pages says when there was more than was read; and when the timeline, IP search or security events find nothing, they say so for the whole window only when every report was read, otherwise naming what could not be checked.
- Google Workspace Audit's `user-timeline` over more than 30 days includes Gmail for the window's last 30 days, saying so, instead of failing to read it; for a deleted account it says that what admins did to it was not read, and how to read it.
- Google Workspace Audit's alert watch no longer loses a suspicious sign-in behind a burst of another event, such as a rule firing hundreds of times: each watched event takes its turn among the 500 a check keeps. A report the watch is refused, or one that keeps failing for more than half an hour, wakes the agents once to say it cannot be read, and once more after Pion restarts if it still cannot, instead of silently dropping out or holding back every alert until it answers.
- Google Workspace Audit's `oauth-apps`, `app-activity` and `link-clicks` say first when they read only part of the window, and `oauth-apps` no longer says a domain-wide delegation was not removed when the removals were read only in part. It names as revoking an app only those who revoked it after they last granted it, not someone who granted it again since.
- Google Workspace Audit's group members, admin role groups and recovery emails no longer flag an address in another of the organisation's verified domains or aliases as outside the domain, and do flag one in a subdomain the organisation does not list or in a domain not yet verified; when the domains cannot be read, the result says the flag compared with the group's or account's own domain only. `admin-roles` labels a role holder that is not a user, possibly a service account, instead of showing a bare ID.
- Google Workspace Containment's `apps` says why each account could not be read, putting down to the admin's role only what the role was refused, never Google being busy or a network failure, and reads a few accounts at a time in a way that cannot crash a release build.
- Google Workspace Audit's alert watch no longer wakes the agents when a phone's model, Wi-Fi address or another ordinary property changes, only when its integrity, bootloader or Google's management of it does.
- Google Workspace Audit's alert watch no longer misses a risky app grant behind thousands of routine ones: an event it keeps only in part, such as grants, a phone's changes or rules above low, is read further back in the window, a bounded number of times, and one still cut short wakes the agents once to say so, instead of the watch reporting nothing new.
- Google Cloud Audit's `audit-logs` searches up to 2,000 projects and folders under an organisation or folder, rather than the first 99 projects of the first 500: it lists them all, searches folders' own logs too, which hold changes made to a folder, and says what it searched, what it did not and why, such as a project pending deletion or more projects than one search reaches, and what it could not read. When the projects cannot be listed it still searches the organisation's or folder's own logs and says so. It keeps the entries already read when a later page is refused or rate limited, not only when Logging fails, says when more entries matched than it kept, and when nothing matches names what it searched and the window, and says that reads of data are unknown rather than absent unless Data Access logging is on. Each entry names the service account key and the delegation behind it, the account a request named, whether it failed and its insertId; a search given only an end reaches 30 days back from it rather than finding nothing, and a principal is matched in lower case. The structured result carries all of this.
- Google Cloud Audit's `scc-findings` reads on past the first page and says how many findings matched in all; `iam-policies` says when Google could not analyse all of it, such as groups or custom roles the account cannot read, says to narrow a search Google ran out of time on, and keeps its answer when the projects pending deletion cannot be checked; and `find-resources` reads page after page before saying nothing matches a name. Each says when it shows only part of what it found, and `iam-policies` that deny policies are not evaluated.
- Google Cloud Audit's alert watch no longer goes quiet unsaid: Security Command Center not activated, refused or turned off, a sign-in that expired, audit logs it could not read or read to the end, or folders and projects it could list only in part wake the agents once each time it happens, saying what to change, while a failure that passes holds the watch back for half an hour at most rather than skipping what it would have found. `audit-logs` no longer shows only one of two projects' entries that share an insertId and a time, while still showing an entry a log view also returns once.

## [0.8.0] - 2026-11-21

### Added

- An Investigation an agent opens shows a notification as soon as it is opened, even with Pion in front, naming the agent, the Investigation and its objective; clicking it opens the Investigation.
- Pion's banner artwork is kept in the repository, so its README screenshots can be retaken over it with `scripts/readme-shots.sh`.
- Click a tool in the sidebar to open its page where a conversation would be: where it stands and the button it needs, the agents it is assigned to, which you add or remove there, its watch for new alerts (how many checks, what the last one found, when the next is due, and each wake with the agents it woke), the tools it offers, and its activity since Pion started, newest first: which agent called which of its tools, how long each call took and why any failed, its sign-ins and sign-outs, a sign-in, token or credentials it is missing, why it could not be offered to agents at all, and each check for new alerts. A run of the same line, such as checks that found nothing, shows as one, saying how many times and since when.
- cve.now in Settings › Tools, with nothing to set up: agents look up a CVE, GHSA or OSV entry, search for vulnerabilities by product, package or whether they are exploited, read feeds of new and critical ones, and check a project's dependencies, through cve.now's free MCP server. CVEs joining the top 10 of its Index, the worst of the past seven days, wake the agents it is assigned to; Pion reads it every hour.
- Cloudflare Radar in Settings › Tools, signed in with any Cloudflare account: agents read Internet-wide attack and traffic trends, outages, BGP hijacks and route leaks, network, IP address and domain details, and URL scans, through Cloudflare's Radar MCP server.
- Google Workspace wakes the agents it is assigned to for audit events that mean an attack, checked every five minutes with the sign-in it already has: suspicious and blocked sign-ins, leaked passwords, hijacked accounts, government-backed attack warnings, admin privileges granted, primary admin, SSO and 2-step verification changes, compromised devices and rules that fired above low. Agents read them with its new `security-events` tool.

### Changed

- The Grafana you run is called Self-Hosted Grafana in Settings › Tools, as Self-Hosted Sentry is, so it is told apart from Grafana's MCP server.
- Unrestricted access is off until turned on with `defaults write com.pdparchitect.pion AllowUnrestrictedAccess -bool true`; until then Settings › Bots hides it, and agents that had it run restricted, keeping it for when it is turned on.
- Settings › Tools says an account Pion watches is "Watched for new alerts", and the note that wakes its agents is `<tool-alerts>`.

### Fixed

- A link's card under your own message lines up with the right edge of the message, not partway in.
- Tools that watch for new alerts are checked as soon as Pion starts. Before, the first check after launch found none of them ready and skipped them silently, so their activity stayed empty for five minutes. An account's activity also says when it starts being watched, and a watched tool assigned to no agent says it is not checked until it is assigned.
- A tool that works again wakes the agents it is assigned to and tells them, so one waiting on it retries and carries on; nothing told them before. That is when it is signed in again after failing or being signed out, and when a failed tool comes back by itself: a call that works shows it, and every five minutes a failed tool is checked. Its tools are listed in their skills before they are told, even if it never listed them before; its failure mark clears, and its activity says it is working again and who was told.
- Tools that watch for new alerts wake the agents they are assigned to: the watch found none of them, so no new alert, and no CVE joining the cve.now Index, woke anyone.
- An MCP server that needs no sign-in, added by its address, connects and works: Connect finds it answers without one, instead of failing on the sign-in details it does not publish.

## [0.7.0] - 2026-11-19

### Added

- The skill of each tool that wakes its agents for new alerts says what the `<pion-alerts>` note's parts mean and which tool reads the alerts.
- Settings › Tools says which accounts wake their agents for new alerts, and why one could not be checked.
- GitHub lists an organisation's open code scanning and Dependabot alerts beside its leaked secrets, by kind and from a time on, and wakes its agents for every new leaked secret and new high or critical code scanning and Dependabot alerts. A feed the organisation has not turned on leaves the others to be read.
- More tools wake their agents for new alerts: high-severity Microsoft Sentinel incidents, high and critical CrowdStrike Falcon alerts, every SentinelOne threat, users Entra ID newly rates at high risk, Proofpoint threats delivered or clicked through, and open critical and high Wiz issues.
- Wiz issues can be listed from a time on.
- New high alerts wake the agents a tool is assigned to: Pion checks Microsoft Defender XDR's alerts and Google Cloud's Security Command Center findings every five minutes with the account's own sign-in, and tells the agents only where to look and the time window, so they read the alerts themselves and decide how far to go. An account starts from when it is first watched, so its past alerts are not news.
- Google Cloud's Security Command Center findings can be listed from a time on.
- `scripts/scenario.sh --shots` photographs the window over a picture of your choosing with `--background`, its frosted glass showing the picture through as on a desktop, and `--margin` sets how much of the picture shows around it.
- View › Sidebar › Show Tools lists your tool connections at the foot of the sidebar as flat icons in the text colour, light or dark to match the window, with a red dot on any that needs you to sign in or has failed. Click one to see where it stands and to connect, sign in again, edit or sign out; one that needs no sign-in, such as NVD, offers Try Again after a failure.
- Unread conversations carry Noodle's blue dot in the sidebar, beside agents, groups and Investigations alike; a muted group's is dimmed.
- The Usage window shows each agent's mark beside its name when grouped by bot; click it for the agent's profile, to message it, suspend it or anything else the profile offers.

### Changed

- View lists Sidebar before Conversation, as Noodle does.
- The comment popover's icon takes the title's colour instead of the accent.
- GitHub signs in instead of taking a pasted token: register an OAuth app for the organisation with device sign-in turned on and enter its client ID, then approve the code Pion shows on GitHub. Accounts added with a token keep working with it.
- Markdown headings in a message show as bold lines rather than with their # signs, quoted lines are set in with a bar beside them, and a line of dashes draws a rule.
- Lines an agent starts with a dash, a star or a number show as a list, with wrapped lines lined up under the text and a little space between items, and every paragraph, list and code block in a message is spaced the same.
- The conversation's reading column is narrower, about 85 characters to a line instead of 110, so long messages read more easily; the message field narrows with it.
- Sheet buttons such as Cancel and Create, the add buttons in pickers, the unread dot and folder icons take Pion's accent, or the one you chose in System Settings, instead of a fixed blue.
- Link buttons, such as Profiles in Settings › Harness, take Pion's accent too, the same colour as links in messages, instead of the system's fixed link blue.
- Each agent's mark is a chess piece on a flat grey disc, in place of the rings of arcs: a pawn, knight, bishop, rook, queen or king, always the same one for that agent, however it is renamed.
- A group's mark shows its agents' own pieces together, the lead's in front, in place of the people symbol.
- Links in messages take Pion's accent, its deep blue or the accent you chose in System Settings, instead of the system's fixed link blue. In dark mode a deep accent is lightened just enough to read; a bright one is left as it is.
- Pion's buttons, selections and links take its own deep blue, from its artwork, when your accent colour in System Settings is Multicolour, the default; any other accent you pick still applies.
- A new app icon: Pion's pawn on a flat tile of its blue, flat as Noodle's icon is.
- AWS, now AWS Security, signs in through your organisation's IAM Identity Center instead of access keys, and one connection covers every account you are assigned: enter the AWS access portal URL and a permission set's name, and approve the code on your organisation's sign-in page. Agents list the accounts and name one in each lookup, an access key is traced to its own account first, and the connection stays signed in for as long as your organisation lets a session last.
- An agent's skill for each tool says what every option takes, such as a range of 1–50 or a short list of choices, so it picks a value the tool accepts instead of guessing and being refused.

### Fixed

- A tool that needs no key or sign-in no longer offers Reconnect or Sign Out in Settings › Tools; after a failure it offers Try Again.
- View › Enter Full Screen always has its separator above it: Pion now carries its own item, as Noodle does, instead of AppKit's, whose separator a rebuilt menu could lose.
- A message's attachments wrap side by side again: they have the whole column, rather than the share its text leaves, so two annotations fit on a row.
- Google Cloud audit log searches that Google fails every time are read again in small pages, and one that fails partway keeps the entries already found and says where it stopped, instead of ending in an error.
- A name in code that ends like a web address, such as session.id in a code block or report.md in backticks, no longer gets a link preview card.
- Pion opens on the conversation you left it on, or, if that one has gone, on the one with the latest activity, instead of on no conversation at all.
- The button that suggests another agent name sits as close to the field's edge as Noodle's.
- The window resizes much more smoothly, about twice as fast with an Investigation's case record open and faster for every conversation: the case record is Pion's own panel beside the conversation instead of the system's inspector, which made every step of a resize lay the window out twice, even while hidden. Its edge still drags to resize it, and it keeps the width it was left at.
- The background effect shows through the sidebar and inspector as Noodle's wallpaper does, instead of a blurred copy drawn under each that went wild while the window was resized. The Grid's scan and the Glyphs' rain move smoothly as the window changes height, rather than jumping to another place at every step.
- Google Cloud's audit log search names the audit logs, which Logging finds quickly, instead of matching part of every log's name, which made searches across an organisation fail. A failed search is tried once more, and one Logging did not finish says so instead of reporting no entries.
- A service that limits or fails a request says why, such as which quota ran out and for which project, so the person knows what to raise.
- AWS Security's credential report and access-key tracing work: IAM and STS answered in a form Pion did not read. A lookup AWS turns down says what AWS said, such as Security Hub not being enabled or the role lacking a permission, instead of blaming a key.

## [0.6.0] - 2026-11-18

### Added

- Scenarios record as films with `scripts/scenario.sh --video`, as Noodle's do: titles and a backdrop around the recording, closing on Pion's symbol, the camera moving in on the composer or transcript, and sounds for replies. `--no-intro`, `--no-outro` and `--no-titles` leave the title cards out, and `--background` records over a picture or video of your choosing.
- The PHP2Shell scenario plays the investigation as it happens: the team's findings arrive one by one, the case record fills in beside them, and the Investigation moves to Contained.
- A scenario opened to look at, from the picker or `scripts/scenario.sh` without `--shots` or `--video`, stays in its starting state: its timeline plays only when it is photographed or recorded.
- crt.sh in Settings › Tools, with nothing to set up: agents discover the hosts under a domain, including forgotten and staging ones, and the other domains they share certificates with, from every certificate issued for its names in the public Certificate Transparency logs, newest first.

### Fixed

- The case inspector keeps the width you gave it after you visit an agent or group and come back to an Investigation, instead of sometimes narrowing to its smallest and remembering that.
- The Usage window switches back from Disk in less than half the time, with its toolbar in place from the start: on Disk, the period and bot filters stay where they are, dimmed, instead of leaving and coming back late.
- The Usage window no longer holds up while it sums a long history: the last chart stays, dimmed, until the next is ready, and a period, grouping or measure you have already seen shows again at once.

## [0.5.0] - 2026-11-18

### Added

- NVD in Settings › Tools, with nothing to set up: agents find a product as NVD names it, list its new CVEs newest first with their CVSS scores and whether CISA has seen them exploited, read one in full with its affected versions, and see what CISA has lately found exploited.
- Agents open an Investigation themselves for a problem worth its own record, such as one found in a direct conversation, and lead it; you own it as any other, the audit log says which agent opened it, and an agent opens at most three in an hour.
- CrowdSec CTI in Settings › Tools: agents look up what CrowdSec's network has seen an IP address do, one or up to 20 at once, with its reputation, behaviours, the attacks that caught it, MITRE ATT&CK techniques, CVEs, history and scores.
- Sentry and Self-Hosted Sentry, for one you run, even on this Mac or your network, in Settings › Tools: agents list projects, search issues and read an issue's latest event, with its exception, the frames in the service's own code, the request, the user and its tags, only ever reading.
- Clicking a tool's Connected status offers Sign Out, which revokes its sign-in or key at the service where the service allows it, as Google, Okta and GitHub do, and forgets it here; Remove revokes it the same way before deleting the tool.

### Changed

- Saved tool sign-ins, tokens and client secrets are named as tools in Keychain, rather than as MCP connections, which many of them are not.
- Setup Steps have Open in Window, which keeps them in a small window in front of every app while you follow them in the service's console.
- Google Cloud signs in with Google through your organisation's own client, as Google Workspace does, instead of a service account's key file, asking only for Logging's read-only scope and Cloud Asset's and Security Command Center's own; who has access and which resources exist now come from Cloud Asset's read-only analysis and listing by type. Add a Google Cloud account again to use it.
- Editing a catalogue tool lets you change the details you gave when adding it, such as its address or organisation, and no longer shows the header, token address or scope its entry sets; details that move where it points ask for its key again.
- Grafana's and Sentry's MCP servers are offered again in Settings › Tools, marked MCP, beside Pion's own read-only Grafana and Sentry.
- Retire the upgrade step that moved saved tools to their catalogue entries' new IDs. Updates already pass through Pion 0.4.0.
- Grafana's description in Settings › Tools says it is a self-hosted Grafana, without guessing where it runs.
- View › Background lists its animations under Frosted and Solid without an Animation heading or a line under None.
- Pion's own services show their own icons in Settings › Tools, instead of a letter.
- Settings › Tools no longer shows the fixed address of Pion's own tools under their names, and adding a tool no longer notes under its key that it is kept in Keychain.

### Fixed

- Agents no longer post, react or record evidence in a closed Investigation; they can still read it, and ask you in their own conversation to reopen it. Closing it no longer wakes them.
- Agents in the restricted sandbox can run python3, git, make and the other developer tools that come with Xcode or the Command Line Tools, which failed before; they find the tools' own copies first, so each runs at once. The rest of the Mac stays as closed to them as before.
- Google Cloud's access and resource lookups mark what sits in a project pending deletion, which Google keeps listed for 30 days, so it is not taken for live.
- Google Cloud's audit logs for an organisation or folder include what happened inside each of its projects, which keep their own logs, read past Google's first page up to the limit asked for, and look back 30 days unless told otherwise.
- Google Cloud's Security Command Center findings come from Google's current API; the one Pion used no longer answers.
- When a service turns a tool away, Pion's own tools tell a wrong or expired key from one that may not do what was asked, and pass on the service's reason, including Google's and Microsoft's, such as an API not enabled, also when it turns down the request itself.
- Pion's own tools reach a service on this Mac or the local network, such as a Grafana at http://cbk-ops:3000, and say when a service refuses their credentials, finds nothing or limits them, instead of a generic error.
- A tool that cannot reach its service says why, in the system's words, such as a refused connection or an untrusted certificate, instead of only asking to reconnect.
- The Usage window no longer freezes on a long history when you switch between Tokens, Cost and Disk or change the period: it reads usage in the background, and reading a period costs a fraction of what it did.

## [0.4.0] - 2026-11-18

### Changed

- Tools are identified by IDs that never change, whatever a tool comes to be called; tools already added keep working. Pion installs this release before any later update.
- Google Workspace signs in with Google in your browser, as Noodle signs in to Gmail, through an iOS OAuth client your organisation makes for Pion; its service account with domain-wide delegation is gone. Agents see what the admin who signs in may see.
- Grafana in Settings › Tools is now Pion's own, read-only, in place of Grafana's MCP server; an account added before keeps working as a custom MCP connection.

### Added

- Grafana Cloud and Grafana, for one you run, in Settings › Tools: agents find dashboards and the queries behind their panels, run PromQL, LogQL or other queries over a data source, and read firing alerts and annotations, only ever reading. A Grafana on this Mac or the local network can be reached over plain http.
- Each service in Settings › Tools has Setup Steps, a button at the foot of its form: where in the service's console to make the key, token or account it asks for, and the least access to give it, to read or copy and send to whoever sets it up.

### Fixed

- Editing one of Pion's own tools no longer calls it an MCP connection or shows the address it cannot change, drops the notes under its fields, and shows Setup Steps only where a key can be replaced; removing a tool no longer says its sign-in is deleted from Noodle.

## [0.3.0] - 2026-11-17

### Added

- The agent editor has Noodle's Spending Budget: a token limit over a period, after which the agent finishes its turn and waits until older usage leaves the period or you reset it.
- For a harness with voices, the agent editor offers the voice the agent speaks with on calls, and plays each one, as in Noodle.
- Delete Agent and Delete Group, at the bottom of their editors, ask first and say what goes with them, as in Noodle.
- Reactions, as in Noodle: agents' reactions such as 👀, ⏳ and ✅ show on their messages, and right-clicking a message reacts, with More Emoji…; clicking a reaction shows who reacted and lets you change or remove yours.
- Tasks, as in Noodle: View › Sidebar can list the agents' tasks above the conversations, all open ones or only those waiting on you. Clicking one writes to its agent about it, and that message is labelled with the task.
- As in Noodle, the conversation's toolbar says why an agent doesn't answer and offers Sign In, Unsuspend or Kick, and an agent's menu in the sidebar has Organize, Kick and New Session.
- Pasting a picture or file into the message field attaches it, and so does long text; Edit › Paste as Attachment (⌥⌘V) attaches any text, as in Noodle.
- The Dock shows how many conversations wait for you, as in Noodle: muted groups never count, and a group set to mentions counts once a reply names you.
- Your messages say whether they were Saved, Sent, Delivered or Not delivered, and a message's first web link gets a preview card, as in Noodle.
- The Help menu starts with Pion Help, which opens Pion's page, as Noodle's does.
- Pin and Unpin, in a conversation's menu, keep Investigations, groups and agents in a Pinned section at the top of the sidebar, in the order pinned, as in Noodle.
- View › Sidebar has Noodle's choices of the line under each name (description, which Pion shows unless you pick another, latest message or status) and of the order: Newest First, Unread First or an Unread section.
- Search Conversations also finds messages, as in Noodle: Investigations, groups and agents that match come first, then each message that says the term, with the words around it; picking one opens the conversation at that message.
- A file in a message has Noodle's menu: react, Copy, Quick Look, Save…, Show in Finder and Forward…, which sends it on to another conversation with a comment. Files drag out to Finder and other apps, and a file dropped on a sidebar row is forwarded there, or waits in that conversation if it came from elsewhere.
- As in Noodle, an annotation you haven't sent yet waits in its conversation after Pion quits.
- A patch or diff an agent sends opens in Noodle's review: each file's changes, ticking files off as viewed, and commenting on selected lines or marking a region, which waits in the message field as any annotation does.
- Settings › Conversation has Noodle's Message received sound, played when a reply arrives while Pion is in front and by the notification otherwise, and Noodle's Keep one floating conversation.
- As in Noodle, the harnesses Pion installed update by themselves while it runs (unless turned off in Settings › Harnesses), and agents stopped by sleep start again as soon as the Mac wakes.
- A conversation in a window of its own has Show in Main Window, as in Noodle; its window opens again where it was when Pion opens, and closes when the conversation is deleted.
- As in Noodle, files dropped anywhere on a conversation wait in its message field, the conversation outlined while they are over it.
- Tab in the sidebar goes to the message field and Shift-Tab there goes back, as in Noodle.
- The message field says when nothing can be sent because the agent, or every agent of a group, is archived, as in Noodle.
- In a group, an agent's profile has Reply, which addresses the agent at the start of your message, as in Noodle.
- A group's name at the top of its conversation opens its profile, as in Noodle: what it is for, who is in it, and Edit.
- A voice message's menu has Show Transcript, as in Noodle.
- View › Conversation › Attachments lays out a message's files as Noodle can: side by side, one below another, or stacked; and View › Hide Sidebar (⌃⌘S), as in Noodle.
- Send to Pion, Noodle's Share extension: share text, links, pictures or files from any app's Share menu into an Investigation, group or agent, with an instruction; Pion picks them up as your message, opening if it isn't.
- Services › Send to Pion…, Noodle's Send to Agent…: selected text, a link or files from any app, sent with the same window.
- Scenarios can give agents tasks, pin conversations and show link cards without the network; a new PHP2Shell scenario shows all three.
- Shortcuts actions, as Noodle's: Send to Agent (a message and files to an Investigation, group or agent), Open Conversation and Call Agent, also by voice with Siri.

### Fixed

- The window resizes more smoothly: Solid is now a normal window background and Frosted the system's own frosted glass, which take about a third less work at each step of a resize.
- As in Noodle, Pion opens its main window even when it last quit with it closed, so its other windows come back and a click on a notification has somewhere to open; a sign-in finishing or Send to Pion no longer opens an empty conversation window.
- A reply in the selected conversation while Pion is in the background marks its row and counts on the Dock, as in Noodle. Files dropped on a sidebar row go only where a message could be sent, and a pending file that can't be removed stays and says why.
- An archived agent can be deleted from its editor in Settings › Agents; Delete Agent did nothing for one. A group or Investigation with an archived member can be edited again, and shows that member greyed out until removed, as in Noodle; saving any change failed.
- A picture or file pasted in a conversation while the message field is out of focus waits in the field, as in Noodle.
- A group's lead is marked with a star on its picture in the members grid, as in Noodle, so making an agent the lead no longer shifts the others.
- Closing the welcome asks first, as in Noodle, and leaving counts as Not Now instead of bringing the welcome back.
- Deleting a login in Settings › Harness says so when it can't move its agents back to the default login, and then keeps the login, as in Noodle.
- As in Noodle: long text that can't be attached when pasted stays on the clipboard instead of filling the message field; an agent's voice follows its name until you pick one, and opening Edit Runtime no longer clears the voice; New Agent picks up a harness installed while it is open and needs one to create the agent.
- As in Noodle, a name with several lines or past the length limit, kept from earlier versions, shows its first line, shortened; an agent's first heartbeat counts from what was last said, not from when Pion opened; and a stop that can't be noted in the conversation says so.
- The activity window's scroller hides again when not scrolling, instead of always showing.
- When an agent moves to another harness because its own ran out of usage, or moves back, its conversation says so, as in Noodle.
- As in Noodle, saving an agent with a login profile of another harness uses that harness's default login instead of refusing, and a voice its harness doesn't have leaves the choice to the harness.
- As in Noodle, a pin or notification setting is forgotten once its conversation is deleted, and an archived conversation keeps both until it comes back; pinning something while a group was archived no longer lost the group's pin.
- A voice message shows just its recording, as in Noodle, without a "Voice message" bubble above it; its reactions sit on the recording.
- Archiving an agent takes its conversation out of the sidebar, the Dock count and searches, and out of the window if open, as in Noodle. Archived agents and groups leave nothing unread, and archiving a group takes its shared folders away from its agents, until it is brought back.
- When creating or saving an agent, group or Investigation fails and Pion cannot fully undo it, the error says what failed first, then what could not be undone.
- Group Info's Save stays dimmed until something changes, as in Noodle.
- Each conversation opens where you left it, after Pion quits too, and a message opened from a search or a notification is where its conversation opens, even in a window not open yet, as in Noodle.
- Searching the sidebar no longer slows typing: what was said is searched once typing pauses, in the background, as in Noodle. Messages in a conversation found only by its description no longer fold under Show All.
- A call still ringing when Pion quit rings again when Pion opens, or is left as missed and the agent told, as in Noodle.
- Conversation › Open in New Window stops a floating conversation floating, as the sidebar's does, and both bring forward a window already showing it instead of opening another, as in Noodle. Holding the Call shortcut no longer starts a call and then ends it.
- Sending works as in Noodle: files sent without words say how many there are instead of listing their names, a message sent from Shortcuts marks its conversation read, and Forward… offers only conversations that can take a message, not an archived agent's.
- Files and photos you pick go to the conversation you picked them for, even if you switched to another while choosing, and a photo that can't be read is reported instead of dropped, as in Noodle.
- Changing a group's members or description wakes its agents to read the notice, as in Noodle.
- New messages are found as Noodle finds them: Pion's own notices, such as a new lead, no longer make a conversation unread, reactions (yours included) reach the other agents, an agent that just spoke isn't woken by its heartbeat, and a transcript rewritten within the same second is still read.
- As in Noodle, a reply is read when its conversation is on screen, in the main window, a window of its own or a floating one; before, only the main window's selection counted, even with Pion in the background, and a notification for a conversation open in its own window opened it in the main window too.
- Something going wrong is said over whichever Pion window is in front, a sheet or a floating conversation included, as in Noodle; before, it waited for the main window and went unseen while that was closed.
- Picking a message in search results or in a notification scrolls to it, and a conversation you come back to opens where you left it while Pion runs; before, Pion lost its place in the transcript.
- In a team with a lead, the lead hears your message first, as the team editor says and as in Noodle, also when you send from the message field or with Forward…; before, only an Investigation's opening message did that, and the rest woke everyone at once.
- A call from an agent stops ringing as soon as the agent is archived or deleted, as in Noodle, instead of ringing on until it was missed.
- An agent waiting for sign-in while it runs on a fallback login comes back by itself once that login works again, as in Noodle; Pion checked the agent's own login instead.
- Apple Intelligence is no longer Unavailable in the welcome on a Mac that has it: Pion adds Apple's on-device model once for a new install, where before it waited to be added in Settings › Harness. Removed there, it stays removed.
- In Settings > Agents, an archived agent's picture no longer opens its profile; bring the agent back with its Archived switch first.

### Changed

- New Group, Group Info and the Investigation sheet are one page, as Noodle's Group Info is: what it is for, the members, then shared folders. They no longer have Team and Tools tabs; an agent's tools are set in its own editor only, and a group never changes them.
- An agent's profile shows the status the agent set for itself, as in Noodle, faded once it may be out of date, and what the agent is doing when it set none. It follows a change made in it for an archived agent too, and its Message button is dimmed when there is no conversation to open.
- Settings › General is Noodle's, so generated agent names are Real or Playful, as there.
- Tables in messages sort by a click on a column heading, and the menu in their corner copies a table as CSV or saves it, as in Noodle.
- A long conversation opens quickly, as in Noodle: it shows its newest 100 messages and the 100 before each time you reach the top.
- A file waiting in the message field is Noodle's chip: it copies, drags out to Finder and other apps, and has Noodle's look.
- An agent's and a team's Tools are Noodle's list: each tool has Edit and Remove beside it, and removing one asks first.
- The agent editor's Harness rows are Noodle's: they also say when a harness always has unrestricted access or could not list its models, and choosing another harness starts on its default model.
- An agent's profile is Noodle's card: a close button, Archived for an archived agent, and clicking outside or leaving Pion closes it.
- A conversation's menu in the sidebar is in Noodle's order: where it opens, Pin and Notifications, editing, Show items, the agent's housekeeping, then Stop, Suspend and Archive or Close. Stop shows only while the agent works, and Open in New Window brings a floating conversation back into a window.
- Float on Top is Noodle's: the conversation moves to a small panel that stays above other apps, on every Space and beside full-screen apps, and floats again where it was after Pion reopens. It's also in each conversation's menu in the sidebar. Before, it only raised the window it was chosen in, until Pion quit.
- The agent editor names a harness's default login by its account, as Noodle does, instead of Default.
- Groups and agents in the sidebar come newest message first, as in Noodle, instead of by name; open Investigations still come most severe first.
- Removing an agent from a team or group asks first, as in Noodle, and inline code in messages reads as in Noodle.
- A notice such as an agent moving to another harness, or someone joining a group, shows as Noodle's small centred note instead of a message from Pion.
- The microphone and ⇧⌘D send voice messages, as in Noodle: the recording, with its transcript, goes to the conversation, and agents hear what was said. They used to dictate into the message field. In Settings › Keybindings the shortcut is now Record / Stop Voice Message.
- Pion has no conversation picker: Conversation › Choose Conversation and its ⌃⌥Space shortcut are gone, as is its row in Settings › Keybindings. The sidebar and Search Conversations find conversations; a conversation in a window of its own has no search.
- Settings › Keybindings no longer lists Usage, as in Noodle; ⇧⌘U still opens it.
- In the Usage window's Disk measure, Sign-ins is now Logins: each login's folder holds what its harness keeps there, such as Codex's plugins, not only the sign-in itself.

## [0.2.0] - 2026-11-15

### Added

- Usage, as in Noodle: Pion keeps what its agents use, and Pion › Usage (⇧⌘U) shows tokens, cost and storage for every agent. An agent's profile and its menu in the sidebar open it for that agent.
- A welcome on first launch, as in Noodle: choose an account, and Pion installs it and signs in, then makes a starter team (a lead investigator, a triage analyst and a threat intelligence analyst) in a group they share. Help › Welcome and Set Up Your Team in the empty window bring it back.
- The Help menu has Report a Bug and Request a Feature, which open a new GitHub issue with Pion already chosen as the affected area.
- Settings has a Keybindings tab, as in Noodle: change, clear or reset any of Pion's shortcuts, including New Investigation, Show Inspector, Close Investigation, Capture, Dictate, Call and the annotation shortcuts.
- Voice calls, as in Noodle: call an agent whose harness has voices from its conversation's toolbar, its profile or Conversation › Call (⇧⌘C), with the call's card and what was said in the conversation. Agents can call you too; the call rings in a panel until you answer or decline, and a missed call is left in the conversation.
- Settings has a Groups tab, as in Noodle, to archive a group or bring an archived one back.
- Notifications, as in Noodle: agent replies while Pion is in the background, sign-ins and pauses. Settings > General chooses whether groups notify every reply or only mentions of your name, each group's menu in the sidebar can set its own, and Settings > Permissions shows notification access.
- Settings has a Conversation tab, as in Noodle: message delivery, new sessions, the microphone, descriptions in the @ name menu and web link previews.
- An agent's profile has Suspend beside Message and Edit; a click offers how long, and a suspended agent shows Unsuspend.

### Changed

- Codex, Claude and Apple Intelligence are the harnesses on for a new install and offered by the welcome; Grok, Muse and the rest wait to be turned on in Settings > Harness.
- With nothing set up, the sidebar shows no empty Investigations or Agents headings, and the window says No Agents with a short prompt to create one.
- Settings badges the Harness, Tools, Permissions and Update tabs when they need attention, and is as wide as Noodle's.
- The Agents tab in Settings has Noodle's sparkles icon.
- The activity window shows each entry's time in teal, so it stands apart from the title and output.
- In Settings > Agents, an archived agent says Archived instead of when it was last active, and its switches other than Archived are dimmed.

### Fixed

- An agent archived in Settings > Agents stays listed there, so it can be brought back.
- The activity window shows the arrow pointer over its scroller and Follow Latest button, instead of the text cursor.

## [0.1.0] - 2026-11-15

### Fixed

- Smoother conversation scrolling: unchanged messages reuse their formatted text when rows redraw.
- Background effects and working agents' rings no longer slow the app: both are drawn outside the main thread.
- Dictation no longer changes the message field's height, and its waveform fills the field.
- The message field's + button opens Noodle's attachment menu.
- Evidence and team tool rows expand when clicked anywhere, not only on the chevron.
- A conversation's heading no longer sits under the toolbar.

### Changed

- Pion's sheets use Noodle's wording: an agent's private text is its Backstory, every text field has a placeholder, and small text under the description, backstory, objective, note and team says who sees each one.
- Settings › Tools › Add Tools lists Pion's security services and only the general services that help an investigation: Atlassian, Linear and Notion for tickets and notes; Axiom, Datadog, Grafana, Honeycomb and Sentry for observability; Semgrep, Socket and Sourcegraph for code; Cloudflare; and Exa, Perplexity, Tavily and Parallel Search for research.
- Settings › Agents shows each agent's mark in place of a pencil. As in Noodle, clicking it opens the agent's profile, with buttons to message it in a window of its own or edit it.
- Investigations have no scope. Creating and editing one asks for its title, objective, team and tools; agents are told to stay on the objective.
- Investigations start unassessed, and only their lead agent sets the severity, through the case tool, with a note in the audit log. The toolbar shows it.
- Switching conversations works as in Noodle: the transcript dissolves into the next one while the toolbar, message field and inspector stay in place, so nothing flashes. Clicking a conversation puts the keyboard in its message field; moving with the arrow keys keeps it in the sidebar.
- Pion no longer asks for the camera, calendars or reminders, which it does not use.
- Agents have generated marks of their own, kept through renames, in place of symbols.
- The audit log reads as a timeline grouped by day, with each event named and marked.
- Team members are added and removed as in Noodle's groups, in place of checkboxes. Members are changed from the editor, so the Members toolbar button is gone, as are the sidebar's plus buttons.
- Dictation stops with Return or the stop button; the Done button is gone.
- The agent editor's Runtime section is now Harness, with Noodle's harness, model and reasoning choosers.
- The Grid background ripples with pings that lift and push the dots they pass.
- Background effects carry on under the sidebar and inspector, softened by their frosted glass, and are fainter, so text stands out.
- Sheets use Noodle-style top action bars and rounded text fields, with multiline descriptions and Return left to the focused field. Scenarios use generated agent names throughout their conversations and mentions.
- New agents start with generated names, with a Human option and a button to try another name. Agents and groups can be edited from their sidebar context menus or the conversation toolbar.
- The View menu separates the inspector from display options and keeps the window's background together in one submenu: Frosted or Solid, then the effects Grid, Network and Glyphs. Pion starts frosted, with no effect.
- A Conversation menu replaces Investigation, with search, a conversation picker, separate conversation windows, Float on Top, dictation and Stop. Investigation status and closing stay in the investigation's toolbar.

### Added

- An Investigation or group has a lead only when you choose one: in its editor, right-click an agent and choose Make Lead. The lead hears your messages a few seconds before the others, so the team stops answering all at once, and only the lead sets severity and status. Without a lead, severity stays Unassessed.
- View › Background › Solid gives the window a plain background in place of the frosted glass the desktop shows through. Frosted, the default, brings the frost back.
- Proofpoint TAP, Sumo Logic, Tenable and Censys in Settings › Tools › Add Tools. Proofpoint takes a service principal and secret, Sumo Logic its deployment with an access ID and key, Tenable an access key and secret key, and Censys a personal access token. Agents can see the last hour's email threats and clicks, search logs, see an asset's vulnerabilities by IP address, and see what an internet host exposes.
- Google Cloud and Google Workspace in Settings › Tools › Add Tools, each with a service account's JSON key. Google Cloud takes an organization, folder or project, for audit logs, Security Command Center findings, who has access to what, and resource search. Google Workspace takes the admin to act as, for sign-in, admin, OAuth token, Drive and other audit reports. Both only read, and the key never leaves the Mac.
- AWS in Settings › Tools › Add Tools, each account added with a default region and a read-only IAM user's access key. Agents can look up CloudTrail events, list GuardDuty, Security Hub and IAM Access Analyzer findings, trace an access key to its owner and last use, read the credential report, find EC2 instances by ID or IP address and security groups open to the internet, and query CloudWatch Logs Insights. Requests are signed with the key, which never leaves the Mac.
- AbuseIPDB, urlscan.io, GreyNoise, AlienVault OTX and Have I Been Pwned in Settings › Tools › Add Tools, each with its API key. Agents can see an IP address's abuse reports and whether it is internet background noise, search earlier scans of web pages, find community threat reports that mention an indicator, and check the breaches and pastes an email address appears in. Nothing is reported or submitted for scanning.
- Cloudflare Security, Wiz and GitHub in Settings › Tools › Add Tools. Cloudflare Security takes an account ID and an API token, for DNS records, the account audit log and a zone's firewall events. Wiz takes its data center and a service account's client ID and secret, for cloud security issues and read-only queries over its security graph. GitHub takes an organisation and a token, for its audit log, members and outside collaborators, and secret scanning alerts.
- Splunk, Elastic and Microsoft Sentinel in Settings › Tools › Add Tools, so agents can search logs in SPL, ES|QL and KQL. Splunk takes its address and an authentication token, Elastic its address and an API key, and Sentinel its tenant, workspace and an app registration's client ID and secret. Searches only read; Splunk commands that write or send are refused.
- CrowdStrike Falcon and SentinelOne in Settings › Tools › Add Tools. Falcon takes its cloud and an API client's ID and secret, SentinelOne its console address and an API token. Agents can find hosts and agents, with their status, containment and last activity, and list the alerts and threats raised on them.
- Microsoft Entra ID and Microsoft Defender XDR in Settings › Tools › Add Tools, each tenant added with its directory (tenant) ID and an app registration's client ID and secret. Agents can find users and see their groups, roles and sign-in methods, read sign-in logs and risky users, list Defender alerts and incidents, and run read-only KQL hunting queries.
- Shodan in Settings › Tools › Add Tools: agents can see what an IP address exposes, with its open ports, services and known vulnerabilities, and resolve hostnames and addresses both ways.
- Okta in Settings › Tools › Add Tools: add each org with its domain and an API token, and assign it to agents, who can find users, see their groups, apps and sign-in factors, and search the System Log by user, IP address, event type, failures and time. Nothing changes the org.
- VirusTotal in Settings › Tools › Add Tools: add it with your API key and assign it to agents, who can look up the reputation of file hashes, domains, IP addresses and URLs. Lookups never submit anything for scanning.
- Tool connections can use a token instead of signing in through the browser, as in Noodle: in Settings › Tools, Custom MCP's Sign-in choice of Token takes an API key and the header it goes in.
- Tool connections can also use a client ID and secret, as in Noodle: Custom MCP's Client ID & Secret choice takes the service's token URL and both values.
- Attachments work as in Noodle: add a file, a photo or a capture of a window from the + menu; files show as pictures and cards in messages and open in Quick Look; annotate a file, a link, a region or selected text, from the preview or with Conversation › Add Annotation and Annotate Region.
- Clicking an agent's mark opens its profile, with buttons to message or edit it.
- General, Permissions and Update settings. Released builds update themselves from Pion's own channel, and Pion › Check for Updates looks now.
- Keep Mac awake while agents work, in General settings, as in Noodle.
- Suspend an agent for an hour, four hours, until tomorrow, a week or until unsuspended, from its sidebar menu, as in Noodle. A suspended agent finishes its turn, then waits, and says until when.
- Export an Investigation as one zip, from its sidebar menu, the Export menu in its toolbar or Conversation › Export Investigation…: its details, case record, audit log, messages and attachments, to archive or share.
- Sidebar menus laid out as in Noodle, the same for Investigations, groups and agents: open, edit, status, Show in Finder, Show Activity, then stop, close or archive. Closed Investigations have the menu too. Messages, files, findings, evidence, entities and audit entries have their own menus to copy, look at or find what they show.
- Assign shared folders with read-only or read-and-write access to agents, groups and investigations. Agent editors now have General, Runtime and Tools sections, including harness profiles and reasoning effort. Add, configure and assign tool connections to agents, including from team editors; assignments reach the running agents and can be revoked. Investigations can be edited from their toolbar or context menu.
- Pion's first version: Investigations, groups and agents in one sidebar, each Investigation with an objective, a status, a severity set by its lead agent, a lead agent and a case record of entities, evidence and findings beside the conversation.
- Conversations read as documents: agents' messages fill a reading column with their name above, yours sit on the right, and nothing is folded away.
- A message field with @mentions, attachments and dictation that turns speech into text before you send it.
- An append-only audit log for every Investigation.
- Settings for harness sign-in, agents and MCP tools.
- Scenarios, played and photographed with `scripts/scenario.sh`.
