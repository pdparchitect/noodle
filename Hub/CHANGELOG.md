# Changelog

## [Unreleased]

### Added

- A bot on your Mac that’s shared through this Hub can ask you for approval on your other devices, once you turn that on in Noodle on the Mac. Only you see it, one call at a time. The Hub keeps nothing of it.
- A plan can lend no harness. People on it use shared bots, groups and bots from their own Mac.

### Fixed

- A noodlet someone shared shows the picture its author gave it.
- When another program has the Hub’s port, Settings now says so and which port the Hub uses meanwhile. At the next start, the Hub returns to its usual port if it’s free. Devices that only know the other port still find it.

## [0.87.0] - 2027-01-02

### Added

- Permission questions from noodlets on your Mac reach your other devices through the Hub the bot is shared on, once you turn that on in Noodle on the Mac. Only the bot’s owner sees them.
- Once a day, an idle bot looks through its tasks that haven't changed for two days, and finishes or drops the ones that no longer hold. Choose how often in Settings under Bots, or turn it off.

### Changed

- Messages reach other devices faster when several people are chatting at once.
- Devices get their lists of bots and groups faster when a Hub has many of them.

### Fixed

- A bot suspended until a time says when it continues only once, in the time zone of the device you look at.
- The date a group archives itself is easy to read in the chat.
- A bot paused because its usage ran out now says when its harness needs you to sign in, on all your devices. After you sign in, it continues, or shows again when its usage returns.
- When someone’s plan no longer includes what their bot runs on, the bot now really stops, also for planned wake-ups and heartbeats. Once the plan includes it again, the bot starts by itself and reads what came meanwhile.

## [0.86.0] - 2027-01-02

### Added

- Groups can archive by themselves after a day, a week or on a date, also while your other devices are asleep. The group gets one reminder an hour before.
- Noodlets shared with people on the Hub also open in Noodle for Windows. Share older ones again once to enable it.

### Fixed

- A call ends when its owner is suspended or can no longer open the conversation.

## [0.85.0] - 2027-01-02

### Added

- Paired devices can catch up on reactions to older messages after reconnecting without downloading chat history again.
- Reactions keep the words or file they belong to across paired devices and hosted bots.
- Admins can let people share a noodlet with everyone on the Hub or selected people, without a chat. Updates keep the Hub’s data and each person’s saves.

## [0.84.0] - 2027-01-01

### Added

- Shared noodlets can save settings and progress separately for each person. Sharing again within 30 days restores their saves.
- Someone watching a noodlet live gets their own page, with the same personal saves as on their phone. Secrets stay with the owner. After a dropped connection the page stays ready for two minutes.
- Open noodlets can refresh when their data changes on the Hub or another device, and catch up after reconnecting.
- Bots can ask their owner for a tool when a task needs it. Only the owner can choose a connection or decline.
- Paired devices can find the Hub after its internet address changes. Through Noodle Push, the Hub leaves its address encrypted for each device. Turn off “Find This Hub Through Noodle Push” in settings to use direct addresses alone.

### Changed

- Library keeps its last list while Applet restarts.

### Fixed

- Opening a noodlet while another device checks for updates no longer causes an unnecessary full download.

## [0.83.0] - 2027-01-01

### Added

- A phone updates a noodlet it already has by downloading only what changed, not the whole noodlet again.
- For bots running on this Mac, only the bot’s owner can see and answer noodlet permission questions on a paired iPhone or iPad.
- A paired iPhone can now refresh the Bots widget from a compact, read-only list. Removing the phone also removes its widget access.

## [0.82.0] - 2027-01-01

### Added

- Activity shows the model a bot is running on, as its harness reports it, and logs a line when it changes.
- People who can see a noodlet card in a conversation can now play its preview video there.

### Changed

- Devices can now tell which noodlets support a game controller, even when their category is Games.

### Fixed

- When a bot switches logins, its owner now sees the temporary login in Activity and a notice in their direct conversation.

## [0.81.0] - 2026-12-31

### Added

- Run `messenger --version` to see the version and build that came with the Hub.

## [0.80.0] - 2026-12-31

### Changed

- Private shares now expire. Anything shared without an end expires one day after the updated Hub first starts.

### Fixed

- Large transfers to and from computers keep going past two minutes while an updated device checks on the copy.

## [0.79.0] - 2026-12-31

### Added

- The last picture of a computer’s screen is kept for its owner’s Library, and deleted with the computer or when it goes to somebody else.

### Fixed

- Something you share privately is shared once, also when the connection drops and you try again.
- Files from private shares that a stopped command left behind are deleted.

## [0.78.0] - 2026-12-30

### Added

- People can pin their noodlets, computers and browsers beside their bots and groups in the Hub’s space, and put their pins in the order they want. Both are the same on all their devices.
- People’s own noodlets, computers and browsers show in Noodle’s Library and open from there, without a card a bot shared. So do the noodlets a bot shared with them sent them, for as long as it is shared with them.
- Usage has a **Tasks** measure: how many tasks bots completed over the period, by bot, user, harness, profile or model, counted once each from this version on, with the average tokens and cost per task.
- People can share files and secrets with their bots here privately, and bots can ask for them. The Hub keeps them encrypted, with its key in the Keychain, and deletes them once used, expired or removed.

## [0.77.0] - 2026-12-30

### Added

- Turn browsers off, for everyone in Settings > Plans or for one plan in its editor, as you can computers and noodlets. People keep their browsers for later, but neither they nor their bots can use them, and any browser they’re watching closes. Their bots aren’t reminded about tabs they left open either.

### Fixed

- When you turn computers off and on again, people’s devices list them again without reconnecting. A device that connected while they were off kept an empty list, and saving a bot there could take the bot’s computers away.

## [0.76.0] - 2026-12-29

### Added

- Turn computers or noodlets off, for everyone in Settings > Plans or for one plan in its editor. With computers off, people keep theirs for later, but neither they nor their bots can use them. With noodlets off, bots make none and people can’t open any. Anything of the kind they have open closes.

### Fixed

- Turning off Run on Hub, for everyone or for a plan, also closes the noodlets people are watching on this Mac. They stayed open until each person closed them.
- The Hub opens again by itself when macOS closes it, as it can when the disk runs low, so bots and devices are not left offline. It stays closed when you quit it. This goes with Open at Login; macOS may say that Noodle Hub can run in the background.

## [0.75.0] - 2026-12-29

### Added

- Choose whether people can run noodlets on this Mac with Run on Hub: for everyone with Allow Run on Hub in Settings > Plans, or for one plan in its editor. When it is off, noodlets run only on people’s own devices; bots still build and test theirs here.

## [0.74.0] - 2026-12-28

### Added

- Bots can give a noodlet an icon, a mini window, menus of its own in the Mac’s menu bar and Bluetooth devices, and can let it keep running when its window closes. The noodlet runs in Noodle Applet 0.35.0 or newer.

## [0.73.1] - 2026-12-28

### Security

- Restricted bots on a Mac can no longer read the arguments and environment of your other running programs, where keys are sometimes passed.

## [0.73.0] - 2026-12-27

### Added

- Bots’ statuses reach the Mac and iPhone with when they were set, so each device can show how old one is.
- People's devices can browse and change the files of the computers they keep on this Hub, open a terminal of their own in them, and watch and use one live without a bot's card, once their Noodle offers it. Noodle Computer needs its update too.

## [0.72.0] - 2026-12-26

### Changed

- Bots keep tasks for what is still to be done, not for news. A task that waits on you is titled with the thing you need to do, such as “Pick a date for the offsite”, and its note says how and what happens next.
- Bots the Hub keeps that still have the default sparkles icon and no picture, archived ones included, each get one of Noodle’s drawn faces, one that suits their name and that no other bot wears while any is left. It happens once, and everyone who talks to the bot sees the same face: a bot whose icon someone chose keeps it, and one whose face is taken off never gets another. Bots made in Noodle Terminal and imported ones get one too. A bot that runs on someone’s Mac gets its face there.
- Bots start sooner after the Hub opens: each bot’s workspace is brought up to date once at launch instead of twice.

### Fixed

- The Hub no longer stalls while several bots wait on Noodle Computer at once, as when a computer is being made and large files are copied to or from others.

## [0.71.0] - 2026-12-23

### Changed

- Bots on Claude Code can no longer make Claude artifacts, the pages Claude Code can publish on claude.ai. The Hub turns the feature off for every bot, whatever is enabled on the person’s claude.ai account, so a bot’s work stays in its conversations.
- Bots on Claude Code no longer schedule cloud agents, send notifications to the Claude app, share guides or publish plugins through the Claude account, and no longer keep Claude Code's own hidden memory or in-session schedules. The Hub turns these off for every bot: bots remember in their own memory file and wake themselves with the Hub's wakes, which survive restarts.
- Bots on other harnesses no longer act on the person's accounts or keep hidden memories either: Copilot sends no session to the GitHub account's history and runs without its built-in GitHub servers, and restricted Copilot bots keep Copilot Memory off; Muse runs with contributor mode off whatever the person set; Grok Build runs without its own memory, cloud agents or feedback tool; and Codex keeps its memories off.
- The Harness menu in a bot’s Edit sheet, in Settings → Bots, shows every harness’s profile, **Default** for a harness’s own login, once the owner’s plan lends any named profile. Before, only the named profiles showed one.

### Fixed

- A Claude Code bot on Amazon Bedrock whose sign-in has ended now pauses with “Paused: sign-in needed” and offers Sign In…, and continues once you sign in, instead of showing as ready while every turn fails with “Could not load AWS credentials”.

## [0.70.0] - 2026-12-21

### Added

- A Claude Code profile, the Default one included, can sign in with Amazon Bedrock instead of a Claude subscription. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock.
- An OpenCode profile, the Default one included, can sign in with Amazon Bedrock instead of OpenCode's own sign-ins. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock's models.
- An OpenCode profile on Amazon Bedrock lists only the Bedrock models its AWS account can run in the profile's region.
- OpenCode signs in from Settings instead of Terminal: choose a provider, then enter its key or sign in in the browser. An OpenCode without this falls back to the Terminal command.
- Kick on a bot waiting for sign-in, in Harness settings, opens the sign-in of the login it runs on, for every harness and for Amazon Bedrock.
- A Codex profile, the Default one included, can sign in with Amazon Bedrock instead of ChatGPT. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock with the same models.
- A bot on Amazon Bedrock whose model the AWS account cannot use now says so, naming the model and region, instead of asking you to sign in again.
- The Usage window and the usage your devices see can group by **Profile**, breaking usage down by each harness login, the Default one included, and counting a temporary fallback login apart. Usage from before this version shows as Earlier Records.

### Fixed

- A bot that moved to another login because its own ran out of usage starts there again after the Hub restarts, without saying so again in its conversation, until its own login’s usage comes back.
- A bot paused because its fallback login needs signing in says so, such as “Paused: usage limit reached · Bedrock needs sign-in”.
- Usage from harnesses that include cached tokens in their input, as newer versions of the Agent Client Protocol do, now counts those tokens as cache reads instead of new input.
- FX usage now keeps tokens read from the cache apart from new input. They counted as new input before, so FX bots used up their budgets far too fast.
- Usage now includes what Codex subagents use, which was left out, so a bot’s budget and its plan’s token limit count it too.
- Usage no longer counts a Claude Code session’s whole history again each time its bot restarts, which inflated tokens and cost several times over, most of all on Amazon Bedrock. Usage recorded before this version keeps the inflated figures.

## [0.69.1] - 2026-12-18

### Fixed

- Tool connections, computers, browsers and applets on the Hub are now limited to bots that run there. Bots shared from another device use that device’s tools.
- Bots retrying at the same time no longer skip an available profile when another bot or Settings checks the same login.
- A bot is told when it loses a computer or browser that is no longer listed, as it is for one still listed.

## [0.69.0] - 2026-12-16

### Added

- Bots on the Hub can check the progress of their active tool calls, including calls from background scripts.
- **Settings → Tools → Assignments** shows how many bots use each connection. Search by name or description and switch access on or off for each bot.
- Bots can report how long a tool connection took. Where available, they can also tell you how many requests it sent, how often it retried and how much time it spent waiting for replies or retries.

### Changed

- Gmail, Google Calendar, Google Docs and Google Drive now appear in alphabetical order without the **Experimental** badge.
- A tool that needs signing in again now says to reconnect it in Tools, rather than in Settings → Tools.

### Fixed

- Bots skip fallback profiles that cannot confirm sign-in and announce a switch only once the new harness is ready. If no fallback is available, they wait for usage to reset.
- Exporting a bot or group whose name has a slash now works, and the export is named without characters Windows doesn't allow in file names, such as a colon, so it can be moved to a Windows PC.

## [0.68.0] - 2026-12-14

### Added

- A bot can withdraw a call it is still waiting for you to approve, such as one it no longer needs; it leaves Approvals on your devices.
- The Hub writes to the Mac's log each time a bot's harness starts, is stopped and exits: the bot, its harness and profile, why it was stopped, and the exit status or signal, as a warning when the harness ended by itself. Read them with `log stream --predicate 'subsystem ENDSWITH ".runtime" AND category == "lifecycle"'`. A profile's name shows as `<private>`; logins and what bots say are never written.
- Paired devices receive each task’s priority and creation time. Devices that haven’t been updated still list tasks as before.
- Paired devices receive the message each task is about, so opening the task shows it.
- A bot’s owner can watch its activity as it happens, from Noodle on their Mac, Noodle Mobile or Noodle Terminal. People the bot is shared with can’t.

### Changed

- Signing in to an MCP server that has no client registration now also works when the server refuses the Hub's published client details but takes any client ID: the Hub checks this before the browser opens and signs in with its own name as the client ID.

## [0.67.1] - 2026-12-12

### Changed

- An archived bot's or group's picture in Settings now opens its profile, with Unarchive and Delete, which asks first.

### Fixed

- Bots get a reminder to reread changed tool instructions even when the skill description stays the same.

## [0.67.0] - 2026-12-10

### Changed

- **Export…** in the menu saves the Hub's groups along with its bots, in one `.noodleexport`, and **Import…** takes such an export from Noodle or another Hub for one of the Hub's people. `.noodlebot` bundles can no longer be imported.

## [0.66.1] - 2026-12-08

### Fixed

- Agents no longer wait about two seconds each time they run python3, git or another of macOS's developer tools from /usr/bin.

## [0.66.0] - 2026-12-05

### Added

- Local Models offers Qwen4 35B-A3B and its OpenUncensored and OBLITERATED editions for text and tool calls on Macs with at least 48 GB of memory.

### Changed

- In Harness settings, the Profiles link shows how many additional profiles you’ve configured for each harness.

### Fixed

- Changing a bot’s harness saves its provider and login together. A configuration that exceeds the size limit leaves the previous settings readable.
- Hub bots on token-limited plans wait when usage history is unavailable. Once spending can be verified, bots with tokens left resume automatically. Unlimited plans keep running.
- Retrying computer creation after a registry write fails no longer leaves a duplicate when the provider can undo the first creation.

- JSON attachments keep their original contents when sent or downloaded. Files with the same attachment ID in different conversations open the correct copy.
- Messenger confirms saved messages and keeps their files if the inbox check or conversation timestamp update fails. An interrupted file import can be retried with the same ID.
- Recording a delayed voice call or shared message keeps the conversation’s most recent activity time.
- Reactions on a message that also appears in imported history now update the visible copy.
- Bots can read a large Messenger inbox in batches. Messages and reactions stay unread until their batch is collected.
- Bots can page through older Messenger history even when an earlier import duplicated a message. Messenger reports an error if the requested page boundary is missing.
- Noodle Hub opens in each macOS account with Fast User Switching and can use a separate device pairing port for each account.
- Importing group history preserves the 12-wake limit and lets a bot schedule follow-ups when someone writes to it.
- Repeated Codex token reports during a session no longer inflate recorded usage or trigger spending limits early.
- Removing a tool connection preserves other pending sign-in deletions. Cleanup checks which connections are still saved before deleting credentials.
- When a bot restarts, it is notified of wakes that fired before it could read them.
- Importing group history preserves unread live messages. Overlapping or retried imports keep one copy of each message.
- On macOS, changing a bot’s saved profile during startup now takes effect on the next launch. The launch already in progress uses the profile whose credentials were checked.
- If a restricted Claude Code bot receives a new login during a turn, a late authentication error retries the interrupted turn on that login before switching harnesses. A launch that never reaches Claude leaves the previous login eligible.
- Restricted Claude Code starts record the selected profile and the credential file’s fingerprint and expiry for troubleshooting. Out-of-range expiry timestamps no longer crash the credential countdown.
- Running bots now receive updated credentials while another profile is waiting for renewal. A queued Codex renewal that times out can no longer overwrite a later sign-in.
- Bots can start on an available login while another profile is waiting for its credentials to renew.
- Signing in to a Claude Code profile during renewal now preserves the new sign-in for running bots. Replacement Claude Code and Codex logins can renew immediately after a previous login failed.
- Claude Code now retries an eligible login and keeps the interrupted turn when it reports an expired OAuth access token without its usual sign-in prefix.
- Cancelling image generation now reports cancellation. If the helper exits while receiving a prompt, the bot gets the helper’s error message.
- A late harness login check can no longer show a profile as signed in after sign-out or tell a bot to retry that old login.
- The Activity window’s scrollbar thumb has fully rounded ends.
- Bots on a fallback pick up edits to their saved login. A plan tries its available profiles on the current harness before moving to another harness.
- A delayed group wake no longer wakes a bot twice after a mention or restarts a bot removed from the runtime roster.
- Cancelling a sign-out before it starts now keeps the profile signed in. Sign-in prompts are checked against the selected harness.
- Held bots wait for their previous process to exit before resuming. Bots preserve their saved settings across fallback crashes and their pause reason across late exits.
- Idle bots can return from another harness to an allowed profile while their saved login is still out of usage.

## [0.65.3] - 2026-12-04

### Changed

- On supported Macs, Hub connections can negotiate hybrid post-quantum key exchange while continuing to authenticate paired devices with P-256.

### Fixed

- Mac Hub connections check the current authentication pin before sending or accepting another stream on an open connection.
- The Hub reports an unreadable pairing identity at startup and keeps its listener closed until the identity is restored.

## [0.65.2] - 2026-12-03

### Changed

- Agent instructions group shared folders by conversation and preserve each team's description when several teams share a path.

## [0.65.1] - 2026-12-03

### Fixed

- Stopping the Hub during listener startup keeps its listeners stopped. Turning off **Open Port on Router** still requests removal of the last mapping after a failed renewal.
- Harness restarts wait for the previous runtime to stop. New Session preserves the saved session if shutdown fails, and edits made during a switch apply to the next start.
- A paused fallback retries when its own usage returns. Returning to the primary harness preserves safety stops and pauses that need session recovery.

- Editing a tool connection from a connected app preserves its token or client authentication settings and saved credentials when the service address is unchanged.
- The Usage window opens wide enough to show all of its toolbar: Period, Bot, User, Group By and Measure, Disk included.
- **Usage › Disk** shows None for Harnesses when the Hub has installed none of its own instead of Zero kB.

## [0.65.0] - 2026-12-02

### Added

- **Export Bots…** in the menu saves the Hub's bots to move to another Hub or Server, and archives them here. **Import Bot…** takes a bot saved by Noodle or another Hub for one of the Hub's people.

- A group your Mac keeps can have this Hub's bots: the Hub keeps a copy of it for them to take part from, which only that Mac lists, changes and writes in for you. Your other devices don't see it, and its lead here can't change who is in it.
- Bots in a group are told where each member runs, by the machine's name, and whether that is another machine than their own.

### Fixed

- A notice to a bot that one of your devices runs, such as an admin's notice to its group, reaches that device, once it is connected.
- Reactions and chat effects from a device's bots in groups here are kept under the bot that made them.
- A message a device wrote while it could not reach the Hub keeps the time it was written, never later than when it arrives nor before its conversation began.

### Changed

- The copy of a group a device keeps starts with the group's latest 50 messages, marked as said before. They wake no bot, and the bots can read back through them.
- Unpairing a device no longer deletes the bots it runs here: they stay in their groups and conversations, offline, and come back when one of their owner's devices pairs again. Delete one to remove it.

## [0.64.0] - 2026-12-01

### Changed

- Each bot's heartbeat and access are kept in its own `agent.json`, so they travel with the bot when its folder is copied. This version moves them there from Noodle Hub's preferences, so it is a required step before later updates.

### Fixed

- A Codex bot whose login is missing waits for sign-in, as a Claude Code bot does, instead of being reported as stopped unexpectedly.
- A bot whose login runs out of usage continues only on a login its person's plan lends. With fallback turned on, the Hub's fallback list could move a guest's bot onto a login their plan did not include, such as the owner's own.

## [0.63.0] - 2026-11-30

### Added

- A user's groups can have bots that run on their own Mac beside the Hub's bots. Only the bot's owner adds it. Its replies wake the group's other bots, it can lead the group as any bot can, and while its Mac is not connected it is listed to the other bots as offline and they carry on without it.
- A bot is told when its person gives it a computer or browser, or takes one away or deletes it, and is woken to hear it.
- The Hub writes to the Mac's log (Console, or `log stream --predicate 'subsystem ENDSWITH ".hub"'`) what its Activity window keeps, refusals included, and also each device connecting and disconnecting, any device that is not paired being turned away, named by its key's fingerprint and at most once an hour, and each bot that cannot run, whose it is and why. Tokens and what anyone says are never written.

### Changed

- The Hub's calls and notifications through Noodle Push show in the Mac's log under `com.pdparchitect.noodle.hub`, with its other lines, in the categories `calls` and `notifications`, and installing a harness under `com.pdparchitect.noodle.runtime` with its bots. Error details show as `<private>`. Debug and info lines are written only once the `NoodleLogDetail` default is on.

### Security

- Restricted Claude Code and Codex bots, guests' bots on a lent plan included, no longer get the refresh token of the sign-in they work on. A bot holds only the access token, which expires, and the Hub renews the sign-in itself and gives the bot the new one. A sign-in taken from a bot now stops working within hours for Claude Code and about ten days for Codex, instead of lasting until the owner signs out everywhere.

### Fixed

- In a group, a bot's message wakes the group's other bots at once, as in a group on a Mac, rather than waiting for something else to wake them.

## [0.62.0] - 2026-11-27

### Added

- Devin is a harness, off until turned on: the Hub can install it, signs in through Devin's page in the browser, offers the models the Devin account allows, shows the account it is signed in to and lends it like the other harnesses. It leaves out the plugins and MCP servers added to the Devin account, and its self-updates are turned off.
- Settings shows the GitHub account Copilot is signed in to, for its own row and each profile, as it does for Codex and Claude Code.
- Fastmail can be added as a tool.
- Old bot sessions are cleaned up: once a day, the Hub deletes the Claude Code, Codex, Grok Build, FX, OpenCode and Devin sessions a bot has not used for a week, keeping the one it is in, and gives the space back to the disk; sessions left behind by a harness the bot used before go too. Codex, OpenCode and Devin delete their own, started briefly when nothing is running; Codex history they cannot delete goes once untouched for a week. The Usage window's Disk measure has **Clean Up Sessions** to do it now. A bot's own files are never touched.
- The daily cleanup also deletes the temporary files a bot's harness and the bot itself leave behind, once nothing has touched them for a week.

### Changed

- Claude Code bots no longer sync the skills and plugins enabled on the claude.ai account, which are for the account's own Claude sessions and include browser and computer skills for tools a bot does not have, and the copies already in each bot are removed.
- Codex bots no longer download OpenAI's plugin catalog or the plugins installed on the ChatGPT account, which are made for ChatGPT and which no bot used, and the copies already in each bot, tens of megabytes apiece, are removed.
- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

## [0.61.0] - 2026-11-26

### Added

- GitHub Copilot is a harness, off until turned on: the Hub can install it, signs in with a GitHub code, offers the models the Copilot plan includes and lends it like the other harnesses. Its usage reports to GitHub and its self-updates are turned off.

### Changed

- Bots' harnesses run with their usage and error reports to Anthropic, OpenAI, xAI and Meta turned off, using each one's own setting and the standard DO_NOT_TRACK, including bots with extended access, which the network silo does not cover.

### Fixed

- A bot moved to another harness or access mode no longer resumes an old session it had there, which missed everything since. It starts fresh and its next turn catches up from the conversation and workspace, carrying on with unfinished work.

## [0.60.0] - 2026-11-25

### Changed

- A bot's held call now says so in its result's `_meta["noodle/approval"]`, as `{ id, state }`, instead of in `structuredContent`, so a script can tell it from a service's answer; no tool can set that key, so a result carrying it never reached the service.

## [0.59.0] - 2026-11-22

### Added

- Approvals: a bot's call to a tool its service marks destructive waits on the Hub for its owner instead of running. The owner's devices list it with the bot and approve or decline it; an approved one runs on the Hub once, and the bot is told the outcome. Someone a bot is shared with never sees its approvals. The owner's phones away from the Hub are notified of each one, and the notification is taken back once it is decided.
- A conversation's background can be a Metal shader, set from Noodle on the Mac or Noodle Mobile; the Hub checks that it compiles and passes it to every device.
- Local Models offers Qwen3.5 122B-A10B for Macs with 96 GB of memory or more, and Qwen3.8 27B Uncensored, with its refusals removed for security and incident response work, from 32 GB.
- A group can have a lead, chosen in Group Info on the Mac or on iPhone: it hears its person's messages a moment before the other bots, and can add bots it already shares a group with and take members out. Your devices show who leads, and hear of each change.

### Changed

- A tool's name, description and instructions follow its catalogue entry's current ones until you change them, so tools you have not edited pick up renames and improved defaults. A field you changed has a reset button in its corner that puts the default back.
- Local models and image generation run on a newer MLX, with its fixes to Qwen and Gemma tool calls and Qwen's reasoning across turns, and faster prompt reading for Qwen3.5, Qwen3.6 and Qwen3.8.

## [0.58.0] - 2026-11-21

### Changed

- Unrestricted access is off until turned on with `defaults write com.pdparchitect.noodle.hub AllowUnrestrictedAccess -bool true`; until then Settings › Bots hides it, and bots that had it run restricted, keeping it for when it is turned on.
- Removing a tool revokes its sign-in at the service, where the service allows it, before forgetting it here, as Noodle does.

### Fixed

- A tool that works again wakes the bots it is assigned to and tells them, so one waiting on it retries and carries on; nothing told them before. That is when it is signed in again after failing or being signed out, and when a failed tool comes back by itself: a call that works shows it, and every five minutes a failed tool is checked. Its tools are listed in their skills before they are told, even if it never listed them before; its failure mark clears, and its activity says it is working again and who was told.
- Saved tools that cannot be read are no longer replaced when a tool is added or changed: the Hub refuses changes until the file is restored, as Noodle does.
- An MCP server that needs no sign-in connects and works for your bots: signing it in finds it answers without one, instead of failing on the sign-in details it does not publish.

## [0.57.0] - 2026-11-19

### Added

- The Usage window shows each bot's picture beside its name when grouped by bot; click it for the bot's profile, to start a new session, edit or suspend it.

### Changed

- Sheet buttons such as Cancel and Save, the add buttons in pickers and the unread dot take your accent colour instead of a fixed blue.
- Link buttons in Settings take your accent colour, as Noodle's do, instead of the system's fixed link blue.
- A bot's skill for each tool says what every option takes, such as a range of 1–50 or a short list of choices, so it picks a value the tool accepts instead of guessing and being refused.

## [0.56.0] - 2026-11-18

### Changed

- Annotations on a picture that also quote text, as Noodle's Choose Conversation with Context sends them, reach the Hub's bots instead of being refused.

### Fixed

- The Usage window switches back from Disk in less than half the time, with its toolbar in place from the start: on Disk, the period and bot filters stay where they are, dimmed, instead of leaving and coming back late.
- The Usage window no longer holds up while it sums a long history: the last chart stays, dimmed, until the next is ready, and a period, grouping or measure you have already seen shows again at once.

## [0.55.0] - 2026-11-18

### Changed

- Saved tool sign-ins, tokens and client secrets are named as tools in Keychain, rather than as MCP connections, which many of them are not.
- Setup Steps have Open in Window, which keeps them in a small window in front of every app while you follow them in the service's console.
- Editing a catalogue tool lets you change the details you gave when adding it, such as its address or organisation, and no longer shows the header, token address or scope its entry sets; details that move where it points ask for its key again.
- Retire upgrade steps for data from before the 0.43.0 and 0.54.0 milestones: removing bots' copies of the harness command-line tools' own logins, and moving saved tools to their catalogue entries' new IDs. Updates already pass through those releases.

### Added

- Clicking a tool's Connected status in Settings › Tools offers Sign Out, which revokes its sign-in at the service where the service allows it and forgets it here; Remove revokes it the same way before deleting the tool.

### Fixed

- Agents in the restricted sandbox can run python3, git, make and the other developer tools that come with Xcode or the Command Line Tools, which failed before; they find the tools' own copies first, so each runs at once. The rest of the Mac stays as closed to them as before.
- A tool that cannot reach its service says why, in the system's words, such as a refused connection or an untrusted certificate, instead of only asking to reconnect.
- The Usage window no longer freezes on a long history when you switch between Tokens, Cost and Disk or change the period: it reads usage in the background, and reading a period costs a fraction of what it did.

## [0.54.0] - 2026-11-18

### Changed

- Catalogue tools are now identified by IDs that never change, whatever a tool comes to be called; tools already added in Settings › Tools keep working. Noodle Hub installs this release before any later update.

## [0.53.1] - 2026-11-17

### Fixed

- Deleting a login in Settings › Harness says so when it can't move its bots back to the default login, and then keeps the login, as in Noodle.
- A call on the Hub starts from the same recent messages as one on a Mac, without earlier calls.
- A bot's first heartbeat counts from what was last said to it, as in Noodle, not from when the Hub started.
- The activity window's scroller hides again when not scrolling, instead of always showing.
- A bot waiting for sign-in while it runs on a fallback login comes back by itself once that login works again, as in Noodle; the Hub checked the bot's own login instead.
- In Settings > Groups, an archived group's picture no longer opens its profile; bring the group back with its Archived switch first.
- A bot's profile puts its buttons on two rows when there are more than four, so labels like New Session are no longer squeezed.
- In Settings > Bots, an archived bot's picture no longer opens its profile; bring the bot back with its Archived switch first.

### Changed

- In the Usage window's Disk measure, Sign-ins is now Logins: each login's folder holds what its harness keeps there, such as Codex's plugins, not only the sign-in itself.

## [0.53.0] - 2026-11-15

### Added

- Edit in a bot's profile moves it to another harness, login, model or effort its owner's plan lends.
- The Usage window has a Disk measure: a pie chart of the space the Hub takes, by kind or by bot. It shows the last measurement at once and measures again in the background.

### Changed

- In Settings > Groups, an archived group says Archived under its members and its picture is dimmed.
- The activity window shows each entry's time in teal, so it stands apart from the title and output.
- In Settings > Bots, an archived bot says Archived instead of when it was last active, and its switches other than Archived are dimmed.
- Settings > Bots lists only the bots the Hub runs; bots a Mac hosts are edited on that Mac.
- Suspend in a bot's profile is a button like Folder, Activity and New Session; a click offers how long.

### Fixed

- When macOS refuses to change Open at Login, Settings says why instead of the switch silently turning back off.
- The activity window shows the arrow pointer over its scroller and Follow Latest button, instead of the text cursor.

## [0.52.0] - 2026-11-15

### Added

- A bot's Activity window logs each move to another login when usage runs out, and each return to its own. While the bot is away from its own login, the window's title bar names the login it is running on, on the right.
- Tool connections can use a token instead of signing in through the browser. In Settings › Tools, Custom MCP has a Sign-in choice of Browser or Token: paste the service's API key or token and name the header it goes in. Client ID & Secret is also offered: enter the service's token URL with both values, and the Hub exchanges them for access tokens and renews them as they expire.
- The Activity window is easier to scan: times and output are dimmed, each step's name is in bold, and steps are spaced apart.

### Fixed

- The Tools sheets' top bars use the same blue text buttons as the rest of the Hub's settings.

## [0.51.0] - 2026-11-13

### Added

- A working bot can be stopped, from Noodle, Noodle Mobile or the bot's profile in Settings › Bots. Its turn ends at once, along with any sub-agents and background commands it started; it keeps its session and goes back to idle, and its conversation says it was stopped. Only the bot's owner can stop it.

### Fixed

- Bots no longer think you stopped them when the Hub interrupts a long step to hand them a new message. Claude Code reports such an interrupt as the user asking it to stop and wait; bots now know from the start of each session that it comes from the Hub, so they check the step and carry on. Bots also run long commands in the background, so new messages reach them between steps. Claude Code takes this in its system prompt and Codex in its instructions, so it costs nothing per message.

## [0.50.0] - 2026-11-11

### Added

- Local Models, in Settings > Harness, offers larger models for Macs with lots of memory: gpt-oss 120B (96 GB), Qwen3 235B Instruct (192 GB), and Qwen3.5 397B and Qwen3 Coder 480B (512 GB). The list shows only the models the Hub's Mac has the memory to run, and suggests the most capable of them.

### Changed

- Bots keep task notes to a sentence or two in plain words. A note that is too long is refused with how to shorten it, so bots no longer squeeze the spaces out of it to make it fit.
- Claude Code bots now tell Claude that the Hub runs them. Claude Code otherwise reports them as SDK sessions, which currently use a Claude plan's usage limits about twice as fast for the same work ([anthropics/claude-code#97074](https://github.com/anthropics/claude-code/issues/97074)).
- When an update changes what bots are told about using the Hub, each bot is asked once to reread it, so bots that were already running pick up new features such as tasks without being restarted.

## [0.49.0] - 2026-11-10

### Added

- Bots keep a short task list, each task linked to the conversation it came from and marked in progress, waiting or done as they work. Their owners see the open tasks in Noodle and Noodle Mobile, and can write to a bot about one of its tasks; the message is marked with the task so the bot knows which one it's about.

### Fixed

- After an update, the Hub looks for the next one as soon as it opens instead of a day later. An old Hub updates in steps, through each version that moves its data on, so from now on those steps follow one another and end on the latest version.

## [0.48.1] - 2026-11-08

### Changed

- Bots keep their status current: when they wake for messages, a heartbeat or a scheduled wake, they're reminded to update their status or clear it once nothing is in progress.
- When a bot lists who is in a group, it sees which bots are suspended and until when, so it doesn't wait on one that won't answer. Archived bots are no longer listed.

### Fixed

- Starting a Local Mac computer no longer quits the Hub. Starting one briefly restarts part of macOS's network configuration, and a connection that closed while the Hub was writing to it ended the app instead of reporting an error.

## [0.48.0] - 2026-11-06

### Added

- Choose who looks after a harness you installed yourself: in Settings › Harness, its ⋯ menu has Installation › Your Own or Managed by Noodle. Managed by Noodle installs the vendor's current release into Noodle's storage if it isn't there yet, checks its signature, and keeps it up to date, while the copy in your home folder is left alone for you to use in Terminal. The harness's bots restart on the copy you choose. Before, Noodle's copy was used only when you had none of your own, and removed once you installed one. Your Own switches back, and Noodle's unused copy goes the next time the Hub opens. A harness Noodle installed now reads Managed by Noodle instead of Installed by Noodle.
- Bots can be suspended for a while, from Noodle, Noodle Mobile or the bot's profile in Settings › Bots. A suspended bot finishes its turn, then takes no new one until the time runs out or it is unsuspended; it stays listed, grayed, and messages wait for it.

### Fixed

- Plans and devices are offered an FX profile's own models, from that profile's Vercel team, instead of the Default sign-in's.
- Muse Code sign-ins each keep their own sessions, apart from each other and from Muse Code in Terminal. A bot whose saved Muse session can no longer be found pauses with Recover Bot instead of stopping.

## [0.47.1] - 2026-11-05

### Added

- When the Hub's FX sign-in belongs to more than one Vercel team, its actions menu in Settings › Harness, and each FX profile's, has a Vercel Team menu for choosing which team pays for model requests. Bots on that sign-in restart on the new team, and the FX model list follows the team.

## [0.47.0] - 2026-11-03

### Added

- Noodle Mobile can search every message in your conversations on the Hub, including ones your phone hasn't loaded.

### Fixed

- An archived bot is no longer listed under a harness's Needs attention with Kick and New Session, and no longer marks the harness as needing attention.

## [0.46.1] - 2026-11-02

### Fixed

- When the Hub's own Grok Build sign-in is missing, Settings › Harness now offers to sign in instead of saying the account check stopped or timed out.

## [0.46.0] - 2026-11-02

### Added

- A plan can choose which computer types its users may make, such as Shell only. Noodle and Noodle Mobile offer them only those types, and the Hub turns down any other, also from older versions. Plans allow every type until you change them, and computers people already have keep working.

## [0.45.4] - 2026-11-01

### Changed

- The menu bar menu has a line between Pair… and Usage and Logs.
- The Logs window uses a smaller font, so more of the log fits.

## [0.45.3] - 2026-10-28

### Added

- Harness fallback choices can include specific profiles, including several profiles of the same harness. Bots continue on the next available login when usage runs out, keep their model when switching profiles, and return to their saved login once usage resets.
- Profiles can be opted in to usage retries on their own harness. These are tried before the ordered fallback list and work even when that list is off.

## [0.45.2] - 2026-10-28

### Changed

- Bots read a conversation's history the newest 100 messages at a time, and ask for earlier ones when they need them.

### Fixed

- A bot reading a conversation's history no longer has every attachment in it copied into its workspace again each time. In groups with many files this rewrote gigabytes and took a gigabyte of memory every few minutes, slowing the Mac.

## [0.45.1] - 2026-10-27

### Changed

- Bots are told that a Noodle Browser tab can lose unsent work, for example when only a few pages stay loaded at once, so they keep drafts such as post text and files to attach in their workspace and finish a post before opening other tabs.
- In Settings › Bots, an archived bot's picture is shown in grayscale.

## [0.45.0] - 2026-10-27

### Added

- Plans can be duplicated in Settings › Plans: choose Duplicate in a plan's … menu to get "<plan> Copy" with the same harnesses, models and limits, opened so you can rename or change it. Nobody moves to the copy until you move them.

### Fixed

- A bot paused on a usage limit now resumes by itself once usage is back, when the limit resets or the harness reports usage left again, instead of waiting for Kick. This applies to every harness.

## [0.44.2] - 2026-10-26

### Fixed

- Signing in to Grok Build or Muse Code really no longer opens your browser by itself. Grok Build still found a way around the earlier fix. The sign-in code and Open Sign-In Page show as before.
- The checks the Hub runs on a harness by itself, such as sign-in status, model lists and login renewals, can no longer open your browser.

## [0.44.1] - 2026-10-26

### Fixed

- Renewing a Claude Code sign-in no longer shows "A keychain cannot be found to store …" over and over in the half hour before it expires. Choosing Reset To Defaults there could reset your login keychain.

## [0.44.0] - 2026-10-26

### Added

- You can sign out of a harness in Settings › Harness: click its sign-in status for Sign In Again and Sign Out, and, for Codex and Claude Code, the account it is signed in to. Signing out removes only the Hub's own sign-in for that harness; Noodle's and the one you use in Terminal are kept. Bots that use it pause until you sign in again. A profile's sign-in status in Profiles works the same way.

### Changed

- In a plan, the Default sign-in of Codex and Claude Code shows the account it is signed in to, such as "you@example.com · Default", or "Default · not signed in".

### Fixed

- Claude Code bots no longer all lose their sign-in when one bot's Claude Code gives up on a login a renewal had just replaced.
- Bots waiting for sign-in come back once you sign in again: straight away when you sign in in Settings, and otherwise within a few minutes once their sign-in works. Before, they stayed paused, and the profile kept saying "Sign-in required".
- Starting a harness sign-in, install or update in Settings › Harness shows its progress beside the harness's links instead of on a line of its own, so the rows below no longer jump.

## [0.43.1] - 2026-10-26

### Fixed

- Signing in to Grok Build or Muse Code no longer opens the browser by itself. The Hub shows the sign-in code with Open Sign-In Page, so you open the page when you're ready.

## [0.43.0] - 2026-10-25

### Changed

- The Hub keeps its own sign-in for every harness, separate from Noodle and from the harness in Terminal on the same Mac, so they no longer use up each other's sign-ins. After updating, sign in once in Settings › Harness. Plans without a profile lend this Default sign-in. The copies of the Terminal sign-ins the Hub kept for its bots are deleted, and deleting a profile now also deletes the copy of it its bots shared.
- The Hub renews a Claude Code sign-in itself half an hour before it expires and hands the renewal to its bots, so they no longer all renew at the same moment.

### Fixed

- A Claude Code bot whose sign-in has stopped working now stays paused as "sign-in needed", instead of showing as ready again after each automatic retry. It comes back by itself once the login works again, and tries the same login again after 5 minutes, then twice as long after each refusal, up to every 4 hours, so a login the service turned away only for a moment doesn't leave it waiting.

## [0.42.0] - 2026-10-24

### Added

- Bots are told about Noodle Browser tabs they opened and then left unused for six hours, so they can close the ones they no longer need, as they are about computers they left running. Needs the latest Noodle Browser.

### Changed

- Admins stand out in Settings › Users: an Admin tag in the accent colour beside their name, and Suspended in orange for people who are suspended, instead of grey text after their plan.

## [0.41.1] - 2026-10-23

### Fixed

- The Hub uses less memory: the pictures on shared browser tab, computer and noodlet cards are read when a device asks for them instead of being kept for every conversation.

## [0.41.0] - 2026-10-23

### Added

- Groups can be muted from any device. A muted group sends no notification to devices that are away, and what it already showed is taken back. Unmuting it notifies again from the next reply. Bots' own conversations always notify.
- Groups can be set to Mentions only, one at a time or all at once, from any device. Devices that are away are then notified only of replies that name the user as the Hub lists them, by full name or first name alone, not inside code. A muted group stays silent even for a mention.

## [0.40.0] - 2026-10-22

### Added

- Bots on the Hub can send the new pasta effect, `messenger --effect pasta`, for a moment nobody is quite sure about.
- Devices are told why a bot does not answer for now when it waits for Kick, so Noodle on the iPhone can show it with a Kick button.
- Devices are also told when its owner's plan token limit holds a bot, with when it continues, or when the plan no longer lends it, so Noodle on the Mac and iPhone show it in the bot's status rather than only a grey dot.
- Basecamp can be added as a tool.
- The Usage window can group by user and show one user's usage, with tokens, cost and share per person. Usage from before the Hub kept whose bot it was counts for the bot's owner; usage of someone removed from the Hub, or of a bot deleted before then, shows as Unknown.
- When a plan stops lending a model, its editor in Settings › Plans lists the bots that use it, which can't answer until they move, with Change Model… for each and Move All to… for every one on that harness. Settings › Bots marks them "model not lent", with Change Model… too.

### Changed

- The Hub logs how many devices each call rings through Noodle Push, or that none gave it a grant, and when a device gives or takes back its grant, under Calls in Console.
- A bot can call its owner right away when they wrote to it in the last 5 minutes, such as to ask for a call, even if it called less than 30 minutes ago or already three times today. Calls it places on its own keep those limits.

### Fixed

- A bot's call rings its owner's iPhone through Noodle Push even right after the phone locks or Noodle goes to the background on it. Until then the Hub rang only in-app on a phone that still looked connected, which a suspended app cannot show, so the call never reached the phone.
- Noodle Hub no longer grows in memory after Settings was opened once: the closed Settings window kept updating out of sight for as long as the app ran.

## [0.39.1] - 2026-10-22

### Added

- The Hub records in the Mac's system log every command a bot runs: which bot ran it, the program, when it started and ended, and its peak memory. Command lines and output are not logged; they stay in the bot's conversation. To see the last day's entries, run `log show --predicate 'category == "audit"' --last 1d` in Terminal.

## [0.39.0] - 2026-10-21

### Added

- A bot's call rings its owner's iPhone even while Noodle is closed on it or it is away from home, on the phone's call screen with the bot's name, once Noodle on the iPhone is updated. Answering it from there still needs the phone to reach the Hub.

### Fixed

- The Hub no longer grows in memory as devices use it: each request kept a little memory for good, which added up over days.

## [0.38.0] - 2026-10-20

### Added

- A plan can limit how many tokens each of its users' bots use over a number of hours, days, weeks or months, counted over a rolling period. Once a user reaches it, a turn under way finishes and then their bots stop until the period allows more; messages to them still go through and are answered then. Settings → Users shows how much each user used.
- Admins can also suspend and restore regular users from Noodle Mobile.
- Suspend a user from Settings → Users to stop their bots and block their devices until you restore access, keeping their plan and data.
- Bots whose harness takes voice calls (Codex) can call their owner with messenger --call when something needs them now. The call rings on the owner's devices that run a Noodle with calls, until one answers or declines it or 45 seconds pass; the Hub connects the bot's voice only once it is answered. A declined or missed call leaves a card in the bot's conversation and tells the bot. A bot can call at most once every 30 minutes and three times a day.
- Someone watching one of their browsers live from a device can sign in to the page they see with the device's own fields and saved passwords, once Noodle on the device offers it. Noodle Browser on the Hub's Mac needs updating too.
- Bots on the Hub with a computer have a `terminals` tool that lists their own open terminals there, so they can find and close ones they lost track of.

### Fixed

- A bot without a model runs on its harness's default model, even when the plan lists the models it lends, instead of turning messages away.
- A message to a bot the plan no longer lends is kept instead of showing as not delivered, and the bot reads it once it runs again. In a group, the other bots get it at once.
- A bot the plan no longer lends shows as failed instead of ready.

## [0.37.0] - 2026-10-20

### Added

- Settings → Harness shows how much of the plan limits of each signed-in Codex and Claude Code account is used, and when each resets.

## [0.36.1] - 2026-10-19

### Fixed

- Bots on remote Apple models whose saved catalog default is missing or no longer offered send no reasoning_effort instead of an empty one the provider rejects.

## [0.36.0] - 2026-10-18

### Added

- Krea can be added as a tool.
- A plan can limit how many computers and browsers each of its users keeps on the Hub.

### Changed

- Logs are shown in a monospaced font so their columns line up.
- The Hub's bots can no longer bring up a browser's window on the Hub's Mac; they send a card for the tab instead.

### Fixed

- Comments on attachments reach the Hub's bots with what they refer to, including the comment on a marked-up picture, instead of arriving as plain files.
- A message a bot has taken shows as Delivered on your devices straight away, even when the bot does not reply.
- When the model service is too busy to answer a Codex bot, the bot tries again by itself up to three times over the next few minutes instead of leaving your message unanswered.

## [0.35.3] - 2026-10-17

### Fixed

- A Hub reached through your router comes back within minutes, not half an hour, when the router forgets the port it opened, restarts or gets a new internet address, and right away when this Mac joins another network.
- Closed sheets and Settings windows are freed, so the app no longer slows down the longer it runs.
- A closed Usage window no longer keeps reading usage history, which slowed scrolling and typing.

## [0.35.2] - 2026-10-17

### Changed

- A bot that opens a noodlet and then leaves it unused for 15 minutes is asked to close it, as it already is for a computer it leaves running.

## [0.35.1] - 2026-10-16

### Fixed

- The Usage window's bot menu shows the chosen bot's name next to its picture.
- A bot waiting for sign-in comes back by itself again after the bot changed its own status.
- Bots on a Claude Code or Antigravity login pick up a login refreshed on the Hub's Mac while they run, instead of failing with a revoked token.

## [0.35.0] - 2026-10-15

### Changed

- Conversations accept the new background gradients chosen in Noodle and on iPhone.
- The Usage window's bot menu shows each bot's icon beside its name.
- The Usage chart's day breakdown stays inside the chart instead of running off the top of the window.
- On voice calls, bots on the Hub introduce themselves by their own name and speak from their description and backstory, instead of calling themselves Codex.

## [0.34.0] - 2026-10-14

### Added

- Bots on the Hub can stop a computer assigned to them when they are done with it. This needs the Noodle Computer update released alongside.
- A bot on the Hub that starts a computer and then leaves it unused is reminded to stop it: after it has run for 30 minutes with nothing using it for 15. This needs the Noodle Computer update released alongside.

### Changed

- The Hub connects calls to the bot's voice itself, and Macs and iPhones send and receive a call's audio over their Hub connection. Calling needs the Noodle and iPhone app updates released alongside.
- Bots on the Hub know their own name and description, not just their backstory.
- Bots on the Hub say they are on a slow request and keep answering messages while it runs, using their harness's background tasks where it has them, instead of going quiet until it finishes.
- A bot made on the Hub introduces itself as soon as it is ready, and the starter team introduces themselves in their group. This needs the Noodle and iPhone app updates released alongside.

### Fixed

- A Codex bot on the Hub whose request fails, for example after a network timeout, answers the next message instead of staying stuck until Kick.

## [0.33.0] - 2026-10-14

### Fixed

- A long list in Settings → Groups shows its scroll bar again.

### Changed

- Settings → Companions lists Noodle Applet first, then Computer and Browser.

## [0.32.0] - 2026-10-13

### Added

- Bots keep the work you ask them to keep doing in their own assignments file, and every heartbeat does the next round of each item. Bots move such work there from their preferences the next time a heartbeat finds it.
- Phones can ask an idle bot to organize its own files, as Organize does in Noodle.
- Phones show pictures, videos and PDFs in conversations from small previews the Hub makes, instead of downloading each whole file.

### Changed

- A noodlet opened on a phone no longer waits for the Hub to pack its files before the phone knows whether it changed, so a phone can start the version it has at once while the new one downloads.

### Fixed

- Bots no longer settle into only checking their inbox on every heartbeat after a long run of quiet ones; each heartbeat now names the work to do.
- Restricted Muse Code bots start again. Muse Code 1.4.4 and later stopped with "Agent Definition filesystem source failed".

## [0.31.0] - 2026-10-13

### Added

- Bots can set repeating wake-ups on a cron schedule, such as every weekday at nine, for work you ask them to do regularly. A repeating wake-up keeps coming back until the bot cancels it, at most once every five minutes.
- Bots get a built-in skill for keeping their preferences and memory files: a new instruction replaces the one it supersedes, checks that found nothing are not logged, and long files get compacted.

### Fixed

- On a heartbeat, a bot you asked to keep doing something, such as a daily search, does the next round in full instead of stopping after a quick look.

## [0.30.0] - 2026-10-12

### Added

- Bots can schedule their own wake-ups, with a note on what to do then, to come back to work they are waiting on. At most three wait at once, and a bot that has woken itself twelve times in a row waits until someone writes to it.

### Changed

- Settings → Bots shows when each bot was last active instead of when it last had a heartbeat. A busy bot rarely needs a heartbeat, so the old time made active bots look neglected.
- After a bot sends a message, Messenger tells it whether unread messages are still waiting, or asks it to finish anything it left open, so bots follow up instead of stopping after one reply.

## [0.29.0] - 2026-10-12

### Added

- Inkbox can be added as a tool.

### Fixed

- A Codex bot on a voice call can save files and run its tools again. Once Codex had restarted, every command it tried during a call was blocked.
- A sheet can no longer get stuck on screen after the window it belonged to has gone. Its buttons did nothing and only quitting removed it; such a sheet now closes on its own.

## [0.28.2] - 2026-10-12

### Fixed

- Settings and sheets no longer bounce when you scroll them while everything already fits; only content taller than the window scrolls.
- A bot no longer stops partway through its work when the Mac runs low on memory. macOS was closing the helper that runs bots, which ended the bot's current reply.

## [0.28.1] - 2026-10-11

### Fixed

- **Choose Harnesses** turns harnesses on and off again when you press Done; the choices were being dropped.

## [0.28.0] - 2026-10-11

### Added

- Kling can be added as a tool.
- Image Generation, a built-in tool that makes pictures on the Hub, from a description or by reworking a picture. Download Stable Diffusion XL models and pick the default in Settings > Tools; people turn it on for their bots from their devices.
- Apple Intelligence bots can use TensorFold on the Hub's Mac, added in Settings > Harness > Apple Intelligence > Remote Models. The API key is optional.

### Fixed

- Noodle Hub no longer holds up its window while devices load conversations, and no longer re-reads every attachment each time.
- Opening Settings no longer reads every installed harness in full again to check its signature; a harness is checked again once it changes.

## [0.27.0] - 2026-10-10

### Changed

- Sheets that change size hide their content while they resize, animate to the new size and fade the content back in, as Settings does, and never grow taller than the screen; taller content scrolls, with the scrollbar clear of the rounded corners.
- Settings never grows taller than the screen; a tall tab scrolls.
- Noodlet games can put Shift, Control and Alt on controller buttons, and let a button press a key the stick also uses, such as gas on a trigger while the stick steers.

### Fixed

- Noodle Hub no longer reads every conversation from disk every second, and checks what changed for devices without holding up its window.
- Sound in noodlets that play it through an audio worklet, as many web games do, now plays instead of failing to start.

## [0.26.0] - 2026-10-10

### Changed

- Switching tabs in Settings hides the old tab while the window resizes, then fades in the new one once the window has its size, as in Safari.

### Fixed

- **Choose Harnesses** applies its choices when it closes, so the Settings window no longer resizes and moves it while harnesses are turned on and off.
- Noodle Hub no longer reads every bot from disk every second, which kept it busy while idle.

## [0.25.0] - 2026-10-09

### Added

- **Settings → Harness → Choose Harnesses…** turns harnesses on and off. A harness that is off is not lent to anyone, whatever their plan, and its bots do not start. New Hubs start with Codex, Claude Code, Muse Code and Grok Build; Hubs that already ran keep every harness on.

### Changed

- Talking to a Noodle Hub is quicker: the app keeps one connection open and sends everything over it, instead of connecting again for every request. Live views keep a connection of their own.
- Bots can no longer share a noodlet that has no preview; they are told to present it first, so its card shows a picture instead of a plain icon.

### Fixed

- Changes made just as the app connects to a Noodle Hub, such as a conversation pinned on another device, are no longer missed.
- Bots no longer miss new messages because their app never showed them how to read Messenger: each wake-up now points them at the Messenger guide. Thanks to Brad Hallett for finding this.

## [0.24.0] - 2026-10-08

### Changed

- Games bots make can read game controllers directly on iPhone and iPad too, with analog sticks and one controller per player.
- Games bots make keep themselves smooth on phones and TVs, lowering their resolution while they run slowly.

## [0.23.0] - 2026-10-08

### Added

- Devices watching a noodlet live hear when it is still starting or too busy to respond, even on a slow link.
- Play on a phone shows every game bots shared under Games, including ones never opened on the phone.
- Reactions travel both ways between people and a bot that runs on its owner's Mac.
- Chat effects bots send wait on the Hub until one of the person's devices shows the conversation, for up to a day, and play there once.

### Fixed

- Noodlets bots share now show their preview instead of a plain icon: bots are told to present a noodlet rather than just attach it, and a bot that attaches one with no preview is told to present it.

## [0.22.0] - 2026-10-07

### Added

- People can talk to bots that run on their owner's Mac, shared from Noodle. The Hub keeps their conversations and shows the bot online while that Mac is connected; it runs nothing of the bot. Settings → Bots shows which Mac such a bot runs on.

### Fixed

- Restricted bots can no longer connect to other programs on the Mac through local sockets, such as ssh-agent, Docker or other apps' helpers. Internet access and the bot's own workspace are unchanged.

## [0.21.0] - 2026-10-07

### Added

- Coinbase can be added as a tool.
- The Hub keeps each user's pins for its bots and groups, so a pin made in the Hub's space on one device shows on all of them.

## [0.20.0] - 2026-10-06

### Added

- AgentMail, Airtable, Amplitude, Apify, Asana, Atlassian, Axiom, Cal.com, Calendly, Circleback, ClickHouse, Close, Cloudinary, Contentful, Convex, Coupler.io, Datadog, Dropbox, ElevenLabs, fal, Fathom, Gamma, Grafana, Guru, Harmonic, Hex, Honeycomb, Intercom, Lucid, Mem, Mercury, Mermaid Chart, Mixpanel, MotherDuck, Otter, PostHog, Postman, Railway, Read AI, Readwise, Semgrep, Socket, Sourcegraph, Square, Tavily, tl;dv, Upstash, Whimsical and WordPress.com can be added as tools.

### Fixed

- Settings > Network > Name shows the current name, ready to edit, and says to press Return while a change is unsaved.
- Claude Code bots that hand work to background agents now show as working until that work finishes, and the follow-up they post afterwards appears in the activity log, instead of showing "Claude Code ready" while they are still busy.

## [0.19.0] - 2026-10-05

### Added

- People can call their Codex bots, and Codex bots shared with them, from Noodle and Noodle for iPhone. The Hub starts the bot if needed, uses the voice chosen in its editor on the Mac or iPhone, or one that suits its name, and keeps the call and what was said in the conversation. The audio goes between the person's device and OpenAI, not through the Hub. Someone a bot is shared with calls it on its owner's plan, as they talk with it, and the call stays in their own conversation.

## [0.18.0] - 2026-10-05

### Added

- The Hub can be given a name of its own in Settings > Network > Name, so it is not known by the Mac's name. Paired devices pick up the new name the next time they check in, within a minute. Clearing the name goes back to the Mac's.
- People can choose a picture for themselves from their phones and Macs: a photo, or a symbol or their initials on a colour. Everyone on the Hub sees it when sharing a bot, and the Hub shows it in Settings > Users and when pairing a device. Removing someone removes their picture too.

### Changed

- Activity in the menu bar menu is now called Logs, so it is not mistaken for a bot's activity, and its person menu has more room.
- Bots know who owns them from the start, not only once their owner writes to them, and follow a new name.

### Fixed

- Noodlets a bot shares show their names on paired phones again, instead of all being called Noodlet.

## [0.17.0] - 2026-10-04

### Added

- Users can be made admins in Settings > Users. The Hub lets an admin's devices add, rename and remove the users who are not admins, move them to another plan, and invite or unpair their devices, ready for Noodle and Noodle Mobile to offer it. Only the Hub's own Settings makes or changes admins.
- A bot's owner can share it with other people on the Hub from Noodle or Noodle Mobile. Each person talks with the same bot in a conversation of their own, on the owner's plan, and the bot knows them by name. They only talk with it: they see whether it is working but never its backstory, harness or the status it sets, never open its computers or browsers (noodlets it shares open as usual), and cannot edit, kick, archive, delete or share it. Only the owner shares it or stops sharing it, which removes that person's conversation with it. While the owner has it archived, it is gone from the others' devices, and it comes back with their conversations when brought back. Stopping sharing or archiving cuts them off at once: noodlets of it they opened stop working, live views close and notifications of its replies go. Activity records who shared which bot with whom, who stopped, and refused attempts.
- Activity in the menu bar menu lists who added, changed or removed users, made invitations and paired or removed devices, on the Hub or from a device, and every attempt the Hub refused, with its reason. Entries are kept for 90 days, and a person can be chosen to see only what concerns them. However many refused requests a device sends, they never push out the record of a change.

### Changed

- A device that leaves the Hub in Noodle or Noodle Mobile is removed from Users, and Activity records it.

## [0.16.0] - 2026-10-03

### Added

- Apple Intelligence bots can use Ollama on the Hub's Mac, added in Settings > Harness > Apple Intelligence > Remote Models without an API key.

## [0.15.0] - 2026-10-03

### Added

- Keeps each conversation's background for all its user's devices, and makes a small copy of a background video for phones.

### Fixed

- Settings > Groups scrolls a long list of groups, as Settings > Bots does, instead of growing past the screen.

## [0.14.0] - 2026-10-03

### Added

- Devices can archive their bots and groups, and bring them back. An archived bot keeps everything but stops running and takes no messages; an archived group keeps its messages, takes no new ones, and its bots keep running.
- Settings > Bots has an Archived switch for each bot, and the new Settings > Groups tab lists every group with its owner and bots, each with an Archived switch. Click a group's picture for its profile and folder; a bot's or group's profile says when it is archived.
- Apple Intelligence bots can use remote models with the Hub's own API keys, added in Settings > Harness > Apple Intelligence > Remote Models.

### Changed

- Settings > Bots now holds the Heartbeat and Sandbox settings: each bot's row has its Heartbeat, Unrestricted and Apps switches. Click a bot's picture for its owner, harness and status, Show Folder, Activity and New Session.
- Bots use Noodle Applet through an applet tool, like computers and browsers, instead of their own `noodlet` command. The Hub no longer ships the command, and updating removes it, its skill and its mailbox from every bot's workspace. Update to Noodle Hub 0.14.0 before any later version, so the old command is cleaned up.

### Fixed

- Muse Code bots in the macOS sandbox start conversations again. Muse Code 1.4.2-R4684.1 stopped with "deletion registry authority is unavailable".

## [0.13.1] - 2026-10-02

### Fixed

- Mobile can show the titles and previews of shared noodlets without opening them. Update Mobile too.

## [0.13.0] - 2026-10-01

### Added

- Network shows whether devices away from home can reach the Hub, through Tailscale, the internet or your own address, and turns orange when the router could not open the port and nothing else reaches it.
- Open Port on Router says where the router opened the port or why it did not, and each address is tagged home, Tailscale or internet.

### Changed

- Network is laid out like This Mac in Noodle's Hub settings, with Add Remote Address in the list instead of at the bottom of the window.
- Retire naming each bot's owner in its files when the Hub opens, which bots from before 0.6.0 needed. Updates already pass through 0.6.0.
- A noodlet that asks for the local network runs on the device that opens it, which asks the person first; the Hub never streams it.

### Fixed

- A paired device can no longer fill the Hub's memory by sending on a live view or update stream: the Hub closes a stream that sends more than it reads.
- A noodlet a device opens or watches live is checked by Noodle Applet too as the sharing bot's own, as it reads its files, data and secrets, so a bot cannot swap in another bot's noodlet after the Hub's check. Update Noodle Applet as well.

## [0.12.0] - 2026-10-01

### Added

- Paired phones and Macs can run a bot's noodlets themselves instead of watching them live. Only the person who has the bot can open them, and their data and secrets are kept on the Hub, which the device reads while it runs them. A noodlet that uses the camera, microphone or screen is never streamed, since it would get the Hub's; the device runs it. Needs the latest Noodle Applet.

## [0.11.0] - 2026-09-30

### Changed

- A device that falls behind in a live view picks up again from a small picture built on what it already shows, instead of a full new picture about 40 times larger. The Browser, Computer or Applet and the device need their latest versions.
- Live views start live on a slow connection: the first picture comes at a moderate rate and more follows as soon as the device confirms it can take it, instead of the first seconds arriving late.
- Brief wobbles on Wi-Fi no longer make live video lighter than the connection allows.
- A live view on a congested connection asks for one fresh picture and waits for room, instead of asking again after every picture it could not use.

## [0.10.0] - 2026-09-29

### Changed

- Live views stay live on a slow connection: the Hub sends less as soon as a device says pictures are arriving late, instead of letting them pile up in the network and show a second or more behind. Devices need the latest Noodle or Noodle for iPhone for this.

## [0.9.0] - 2026-09-29

### Added

- Settings > Companion Apps lists Noodle Mobile, with a link to join its TestFlight beta.
- Klaviyo and Evernote can be added as tools.
- Games your bots make can show a controller on iPhone and iPad instead of the keyboard, when the game says which keys it uses.

## [0.8.0] - 2026-09-29

### Added

- A status a bot sets through Messenger reaches Noodle on the Mac and on iPhone and iPad.

### Fixed

- In Settings > Bots, a bot's status lines up with Show Folder, Activity and New Session.

## [0.7.0] - 2026-09-29

### Added

- Noodle Hub opens at login, so devices can reach it after the Mac restarts. Turn it off with Open at Login in Settings > Network.
- Kick and New Session work from Noodle on iPhone and iPad for bots on the Hub, with the same questions as in Noodle.
- Noodle for iPhone lists the tool services the Hub offers when adding a tool, as Noodle's New Tool does.
- Noodle for iPhone can set the reasoning effort of a bot on the Hub, from the efforts its model offers.
- The Hub keeps groups of a user's own bots, made and edited from Noodle on the Mac. A group whose last bot is deleted goes with it.

## [0.6.0] - 2026-09-28

### Added

- Settings has Heartbeat and Sandbox tabs, as in Noodle: choose how often idle bots on the Hub wake to check for work, and give each bot unrestricted access or account apps.
- Settings has a Conversation tab, as in Noodle, for message delivery and when idle bots start a new session. Settings > Bots has New Session for each bot, and a bot stopped by the model's safeguards waits for Kick.
- Local Models, in Settings > Harness, offers Qwen3.5 9B, gpt-oss 20B, Qwen3.8 27B, Qwen3.6 35B-A3B and Qwen3 Coder Next for Macs with 16 GB to 64 GB of memory, and Import Model accepts Qwen3.5, Qwen3-Next and gpt-oss models.

### Changed

- Settings opens on Network, now its first tab. Bots comes after Plans, next to the Heartbeat and Sandbox tabs.
- Each bot on the Hub records who it belongs to, so Noodle Applet on the Hub's Mac can list their noodlets under that person. Existing bots are updated when the Hub opens.
- Noodle Computer and Noodle Browser on the Hub's Mac are told whom each computer and browser is for, and group them under those people. Existing ones are updated the next time a device lists them.
- The app icon uses Apple's system blue, the same flat blue as the other Noodle apps.

### Fixed

- Pair… starts from the first step again after the window was closed, instead of reopening on the last one.
- In Settings > Bots, a bot's status now lines up with Show Folder and Activity.

## [0.5.0] - 2026-09-28

### Added

- Settings has a Companions tab to open and update Noodle Computer, Browser and Applet on the Hub's Mac, or download their latest installers. Its badge shows how many have an update.
- A plan can limit which models each harness it lends may use: the link under the harness opens a list to choose them, or All models. Bots on a harness with limited models must use one of them.
- The first launch opens on a welcome, as Noodle's does, that ends in pairing your first device.
- Pair… in the menu bar menu opens a window to pair a new device, under the Noodle wordmark as on the welcome: choose one of the Hub's users or name a new one, then scan its QR code or share its link.
- When the Hub's Mac is on Tailscale, the Hub lists its Tailscale name among its addresses, so devices can reach it wherever they are on your tailnet.
- People can pair more of their own devices from Noodle on their phone. Can Pair Devices, in the actions menu beside each user in Settings > Users, is on unless you turn it off.
- Largest File, in Settings > Network, sets the biggest file people can send to their bots on the Hub, 100 MB unless you change it. A larger file is refused before any of it is kept.

### Changed

- Add User and Add Plan in Settings end in an ellipsis, since they ask for a name.
- Check for Updates in Settings > Update no longer ends in an ellipsis.
- Bots can no longer pop a noodlet window up on the Hub's screen. Their noodlets run out of sight.
- Noodlets the Hub's bots make stay in their own folders, and Noodle Applet runs them there instead of keeping a copy. Update Noodle Applet along with the Hub.
- The Usage window keeps its bot, group, measure and period choices in the toolbar, with the period's dates under the title, totals in one strip above the chart and the breakdown in a table below it.
- Buttons in the rows of the Users, Plans and Bots settings look like links, as in System Settings.
- Invite and Remove in Settings > Users, and Delete Plan, no longer end in an ellipsis, since they ask for nothing more.
- A user's plan is chosen from the Plan submenu of their actions menu in Settings > Users, and shows under their name.
- Quitting the Hub, from its menu or with Command-Q, asks first and says how many people and devices are connected and how many bots are working. Logging out and shutting down are not held up.
- Restarting to install an update asks first in the same way.
- The menu bar menu groups Pair… and Usage apart from Settings…, and Usage no longer ends in “…”.
- The Hub follows the system's light or dark appearance instead of always being dark.

### Fixed

- A file that stops arriving partway, as when a device loses its connection, no longer leaves its pieces taking space on the Hub's Mac. They are deleted after an hour.
- Settings > Network updates the Hub's addresses when its Mac's network changes, such as when Tailscale connects, instead of showing the ones it found when the window opened.

### Security

- A bot on the Hub reaches only its own noodlets and those shared with its conversations, once Noodle Applet on the Hub's Mac is updated. Before, it could list and use every noodlet on the Mac, other people's included.
- Invitations show the Hub's key. Devices show the same key before they join, so the person joining can check it is this Hub.

## [0.4.1] - 2026-09-27

### Changed

- What happens to phones' notifications goes to the system log, under the category Notifications, with any error from iCloud.

## [0.4.0] - 2026-09-27

### Added

- The Hub remembers how far each person has read their conversations, so reading on one device clears the unread dot on their others.
- Phones away from the Hub are notified of new replies.

## [0.3.2] - 2026-09-27

### Changed

- Opening the Hub yourself shows its Settings, so it no longer seems to do nothing. At login it still starts quietly in the menu bar.

### Added

- The menu bar icon shows a green dot while someone is connected to the Hub.

### Fixed

- Each picture's size is sent with it, so Noodle for iPhone keeps its place in a conversation while pictures load.
- Live views keep up on a slow or busy connection: video gets lighter to fit the link instead of arriving seconds late and stuttering.
- Settings, Usage and bot Activity windows open in front of other apps instead of behind them.
- Usage no longer counts a Claude bot’s earlier tokens and cost again each time the bot restarts. Usage recorded before this fix still includes the repeats.

## [0.3.1] - 2026-09-26

### Changed

- Send bot pictures and tool icons apart from their lists to the latest Noodle and Noodle for iPhone, which fetch each once, so lists stay small however many pictures they show. Editing a bot from a device keeps its picture without sending it back.

### Fixed

- Fix a crash when a tool connection fails while the Hub is listing or updating people's tools.

## [0.3.0] - 2026-09-26

### Added

- Reach the Hub away from home. Open Port on Router in Settings > Network asks the router, through UPnP or NAT-PMP, to forward the Hub's port and keeps it open; the router's public address joins the addresses invitations carry, and paired devices pick it up when they next connect. Network says when the router cannot, for example when it sits behind another router or your provider shares its address.
- React to your bots' messages from Noodle for iPhone, and see their reactions there as they happen. Paired devices also see what each bot is doing: working, ready, failed or offline.
- Keep the transcript of voice messages sent to the Hub's bots, so bots read what was said.
- Let the Hub's bots build and share noodlets with Noodle Applet on the Hub's Mac, as they do in Noodle. A noodlet opens live only for the owner of the bot whose folder it came from, however the bot links to it. Install Noodle Applet on the Hub's Mac to use them.
- Show what a bot's browser or computer card points at live to its owner in Noodle, and pass on their clicks, typing and scrolling.
- Run browsers for the Hub's bots in Noodle Browser on the Hub's Mac. People make and delete them from Noodle; each belongs to the person who made it and reaches only the bots they choose. Install Noodle Browser on the Hub's Mac to use them.
- Run computers for the Hub's bots in Noodle Computer on the Hub's Mac. People make and delete them from Noodle; each belongs to the person who made it and reaches only the bots they choose. Install Noodle Computer on the Hub's Mac to use them.
- Keep people's tool connections on the Hub. Each connection belongs to the person who added it from Noodle, reaches only the bots they choose, and keeps its sign-in in the Hub's Keychain, where bots never see it.

### Changed

- Refuse devices that are not paired before reading anything they send. An invitation's code carries a key made for it alone, and only a device holding that code can reach the Hub to join, once; the joining device also proves it holds the key it pairs. A removed device is disconnected at once. Devices join with the latest Noodle or Noodle for iPhone.
- Send conversations to devices a page at a time, newest first, with card pictures fetched separately, so a long conversation loads quickly and never fails for its size.
- A live view of a browser, computer or noodlet in a Noodle Browser, Computer or Applet too old to show it says which app to update.
- Stream live views as video, each picture as soon as it is ready and no larger than the viewer's window, skipping old pictures for a device that falls behind, and take the person's input on the same connection, in order. While someone watches a browser, computer or noodlet, its bot waits until they close the view. A view the Hub cannot open tells the device why.
- Send links to the browsers, computers and noodlets the Hub's bots share as links with their pictures, so devices open them live. Cards the Hub saved earlier become links when it starts.

### Removed

- The Hub's bots no longer call tools on their owner's Mac. Update Noodle on paired Macs along with the Hub.

### Fixed

- Opening the app again brings the copy already running to the front instead of starting a second one on the same data, however it is started.
- Delete a removed tool connection's sign-in from Keychain even when the first try fails. The Hub tries again until it is gone.

## [0.2.0] - 2026-09-25

### Added

- See token use and cost for the Hub's bots by bot, harness or model from Usage… in the menu bar, with the same view as Noodle.
- Add users in Settings > Users and choose which harnesses and profiles they can use with plans in Settings > Plans, where each plan lists what it lends and Edit… switches its harnesses on or off. New users start on the Default plan, which lends nothing until you add to it.
- Pair a Mac running Noodle with the Hub. Invite… next to a user in Settings > Users shows a QR code and a link to copy or share by AirDrop; opening it in Noodle joins the Hub as that user. The device then appears under the user, who can remove it. Each device proves itself with its own key over an encrypted QUIC connection, and invitations work once and expire after 15 minutes.
- See whether the Hub is reachable in Settings > Network: its port and the addresses invitations carry. Add Address records a domain, public address or forwarded port that reaches the Hub from outside your network.
- See who is connected: Settings > Users marks each device that checked in during the last 90 seconds, and Settings > Network counts the people and devices connected now.
- Run the bots people keep on the Hub from Noodle. Each belongs to the user who made it, runs on a harness their plan lends, and talks only with that user; the plan is checked when the bot is made and before every message. Replies reach the user's devices as they are written. Removing a user removes their bots.
- Let the Hub's bots use the tools their owner's Mac lends them. Each call is passed to that Mac, which runs it within what it assigned to the bot; while the Mac is away the bot is told its tools are unavailable.
- See every bot on the Hub in Settings > Bots, with its owner, harness and status, and open its folder or its activity.
- Get Noodle Hub from the Noodle Suite installer, the download table and the website, alongside Noodle's other companions.

### Changed

- Show only Harness, Users, Plans, Bots, Network and Update in Settings for now. Heartbeat, Sandbox, Tools and Companions return when the Hub runs shared agents.

## [0.1.0] - 2026-09-24

### Added

- Try an early development build of Noodle Hub. It does not run bots yet.
- Run Noodle Hub from the menu bar, keeping its bots and data apart from Noodle's. Its Settings cover harnesses, heartbeats, the sandbox, tools, companions and updates, with the same controls as Noodle.
- Check for updates in Settings > Update. Released builds also check once a day.
