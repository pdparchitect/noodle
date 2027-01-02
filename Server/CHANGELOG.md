# Changelog

## [Unreleased]

### Added

- A bot on your Mac that’s shared through this Hub can ask you for approval on your other devices, once you turn that on in Noodle on the Mac. Only you see it, one call at a time. The Hub keeps nothing of it.
- A plan can lend no harness, with `harnesses: []`. People on it use shared bots, groups and bots from their own Mac. `noodlectl user plan` and `noodlectl check` name the bots that would stop.

### Fixed

- A noodlet someone shared shows the picture its author gave it.
- On a Mac, the server starts without a `network` section in noodled.yaml. It stopped with “The local address and port are already in use.”
- On Linux, restarting the server no longer gives every quiet bot a heartbeat at once. It also remembers across a restart how old a bot’s session is, and which logins have run out of usage, so a bot stays on its fallback. The first start with this version still wakes quiet bots once.

## [0.31.0] - 2027-01-02

### Added

- Permission questions from noodlets on your Mac reach your other devices through the Hub the bot is shared on, once you turn that on in Noodle on the Mac. Only the bot’s owner sees them.
- Once a day, an idle bot looks through its tasks that haven't changed for two days, and finishes or drops the ones that no longer hold. Set `task-review` in noodled.yaml to choose how often, or turn it off.
- A sleeping iPhone can hear of new replies, approvals and questions, and of a bot that waits for a sign-in, through Noodle Push. It’s off at first. Turn it on with `noodlectl alerts on`, without a restart. The alert doesn’t say who wrote or what. The phone fetches that from your server.

### Changed

- Messages reach other devices faster when several people are chatting at once.
- Devices get their lists of bots and groups faster when a server has many of them.

### Fixed

- Updating with `noodled setup` on Linux now offers to restart the server, so the new version really runs. Before, the old one went on. If you updated with setup before, restart the server once: `sudo systemctl restart noodled`.
- A bot suspended until a time says when it continues only once, in the time zone of the device you look at.
- The date a group archives itself is easy to read in the chat.
- On Linux, when bots can’t call because the call helper or Opus is missing, such as after an update, noodled says so as it starts, and so does `noodlectl check`.
- A bot paused because its usage ran out now says when its harness needs you to sign in, on all your devices. After you sign in, it continues, or shows again when its usage returns.
- When someone’s plan no longer includes what their bot runs on, the bot now really stops, also for planned wake-ups and heartbeats. Once the plan includes it again, the bot starts by itself and reads what came meanwhile.

## [0.30.0] - 2027-01-02

### Added

- On Linux, Codex bots can call their owner on connected devices. Setup offers optional Noodle Push alerts to wake a sleeping iPhone.
- Groups can archive by themselves after a day, a week or on a date. The group gets one reminder an hour before.
- Noodlets shared with people on the Hub also open in Noodle for Windows. Share older ones again once to enable it.

## [0.29.0] - 2027-01-02

### Added

- Paired devices can catch up on reactions to older messages after reconnecting without downloading chat history again.
- The Hub passes reactions on individual message bubbles to paired devices and hosted bots.
- Admins can let people share a noodlet with everyone on the Hub or selected people, without a chat. Updates keep the Hub’s data and each person’s saves.

### Fixed

- On Ubuntu 24.04, setup installs the bot sandbox’s AppArmor profile when needed. The package includes it for manual installation too.
- On macOS, the Server can start with a fixed port on a specific address, including the default local-only setup.

## [0.28.0] - 2027-01-01

### Added

- Shared noodlets can save settings and progress separately for each person on the Hub. Sending a save again never replaces a newer one.
- Someone watching a noodlet live gets their own page, with the same personal saves as on their phone. Secrets stay with the owner. After a dropped connection the page stays ready for two minutes.
- Open noodlets can refresh when their data changes on the Hub or another device, and catch up after reconnecting.
- Bots can ask their owner for a tool when a task needs it. Only the owner can choose a connection or decline.

### Changed

- Virtual machines can no longer reach services that listen only on the server’s loopback interface. After updating, stop each running virtual machine and start it again.
- New Linux computers check Ubuntu’s signed download list when preparing a base. Before downloading, the service checks for gpgv and the cloud image keyring and names the packages to install if either is missing.
- Library keeps its last list while Applet restarts.

### Fixed

- Deleting a browser while a page starts no longer removes its files from under WebKit, which could stop other browsers on the same Linux server.
- Interrupted commands name the guest operating system that stopped or restarted.
- Removing a virtual machine or container with ncomputerctl now goes through the running service. It stops the computer before removing its files. If the service is stopped, the command tells you to start it first.
- Restarting the service reconnects to the right virtual machine when a process number has been reused.
- Opening a noodlet while another device checks for updates no longer causes an unnecessary full download.
- A noodlet that stores nothing under a name with `noodle.storage.set` can read that name again, as `null`, instead of failing each time.

## [0.27.0] - 2027-01-01

### Added

- A phone updates a noodlet it already has by downloading only what changed, not the whole noodlet again.
- A paired iPhone’s Bots widget can now refresh its read-only list from the Hub without fetching pictures or messages.
- New Ubuntu computers include wl-copy and xclip. Existing ones need wl-copy on Wayland or xclip on X11. In graphical terminals that require Ctrl-Shift-V, use the terminal’s own Paste menu after sending the text.
- Paste text into live Desktop, macOS, Ubuntu and Windows views, focused browser and noodlet fields, and the browser address bar. Existing Mac computers use their built-in clipboard tool. Windows requires a guest agent with Paste support. Paste becomes available when the helper connects or reconnects, even while the view stays open.

### Changed

- Opening a large noodlet from a phone is much faster when nothing changed, as its files are no longer all read again.

## [0.26.0] - 2027-01-01

### Added

- Activity shows the model a bot is running on, as its harness reports it, and logs a line when it changes.

### Changed

- Devices can now tell which noodlets support a game controller, even when their category is Games.
- Bots can use terminals and transfer files while you watch a computer. They still cannot stop it until you close the view.
- Uploads to macOS and Ubuntu computers are no longer held to about 4 MB a second.

### Fixed

- When a bot switches logins, its owner now sees the temporary login in Activity and a notice in their direct conversation.

## [0.25.0] - 2026-12-31

### Added

- Run any server command or service with `--version` or `version` to see its build, even when it is offline. Services also log their build, machine, paths and available features when they start.

### Fixed

- On Linux, rebuilding a Windows, macOS or Ubuntu base keeps existing computers on their original disk and firmware.

## [0.24.0] - 2026-12-31

### Added

- Bash, Zsh and Fish can complete commands, options, paths and names for `noodlectl` and `ncomputerctl` with Tab.
- On Linux, bots can inspect and interact with embedded frames in Browser tabs.
- On Linux, people watching a browser live can switch, open and close tabs, type an address or search, go back and forward, and reload the page.

### Changed

- When listening on all interfaces, the server lists IPv4 addresses before IPv6 and includes Bonjour and available Tailscale names on a Mac.
- Private shares now expire. Anything shared without an end expires one day after the updated Hub first starts.
- On Linux, transfers between service accounts use a filesystem clone where available and otherwise try an in-kernel copy. Filesystems without cloning still need room for both files.
- On Linux, Browser and Applet check where a website name points before connecting, including after a redirect. Pages restricted to the public web need direct internet access, including on installations that previously used a company proxy.

### Fixed

- Large transfers to and from computers keep going past two minutes while an updated device checks on the copy. Cancelling the copy tells ncomputerd to stop.
- On Linux, browser popups can send sign-in results back to the tab that opened them.
- On Linux servers, scrolling in live views of noodlets and browser pages now moves the content under the pointer.

## [0.23.0] - 2026-12-31

### Added

- The last picture of a computer’s screen is kept for its owner’s Library, and deleted with the computer or when it goes to somebody else.

### Fixed

- Something you share privately is shared once, also when the connection drops and you try again.
- Files from private shares that a stopped command left behind are deleted.
- Browser and Applet include AppArmor profiles for Ubuntu 24.04 so opening the first page no longer stops the service. Both check at startup that WebKit can create its sandbox and explain how to fix a missing prerequisite.

## [0.22.0] - 2026-12-30

### Added

- Linux computers: Noodle Server Computer runs whole Ubuntu 24.04 systems with their own desktop, on either processor with KVM, for people to make, give to their bots and watch, as Windows and macOS computers. The first one sets Ubuntu up by itself; each one after it is a copy, ready in minutes. Bots work in bash, with `sudo`, and can install software and run services. A plan names them `ubuntu-24.04` in its computer `types`.
- Each kind of computer says which release of its system it installs, as Ubuntu 24.04, Windows 11 or macOS 27.3.1, and `ncomputerctl list` shows each computer’s.
- People can pin their noodlets, computers and browsers beside their bots and groups in the Hub’s space, and put their pins in the order they want. Both are the same on all their devices.
- People’s own noodlets, computers and browsers show in Noodle’s Library and open from there, without a card a bot shared. So do the noodlets a bot shared with them sent them, for as long as it is shared with them.
- `noodlectl usage` says how many tasks bots completed, in all and in each row, counted once each from this version on.
- People can share files and secrets with their bots here privately, and bots can ask for them. They are kept encrypted and deleted once used, expired or removed. On Linux, a server without the `noodle-tool-key` credential keeps them only until it restarts.

### Changed

- Computers from Noodle Computer’s own images, Desktop and Shell, are called containers, not Linux computers.

### Fixed

- `ncomputerctl set --network` applies to Linux, Windows and macOS computers from their next start, as to containers.

## [0.21.0] - 2026-12-30

### Added

- Browsers on Linux: Noodle Server Browser, nbrowserd, a download of its own beside Noodle Server Applet, keeps the browsers people make and lend to their bots, with their sign-ins, history and downloads, and people can watch one live. Point Noodle Server at it with `browsers:`, limit how many each person on a plan keeps with a plan’s `browsers: limit:`, and turn them off with `enabled: false` under `browsers:` or under a plan’s, as computers and noodlets. Pages can’t reach the server or its local network unless nbrowserd’s `local-network: true` allows it. Each browser downloads up to 2 GB a file, four at a time, and all of nbrowserd’s pages together use at most half the server’s memory. Bots upload files to pages, take screenshots and fetch downloads with nbrowserd and the server running as their own accounts, as installed.

### Changed

- nappletd’s `clients:` decides who may run noodlets, as its file says; the service no longer sets it.

### Fixed

- When you turn computers off and on again, people’s devices list them again without reconnecting. A device that connected while they were off kept an empty list, and saving a bot there could take the bot’s computers away.

## [0.20.0] - 2026-12-29

### Added

- Turn computers or noodlets off with one line, for everyone or for the people on a plan, keeping the rest of their settings: `enabled: false` under `computers:` or `applets:`, or under a plan’s. People keep their computers for when they’re back, but meanwhile neither they nor their bots can use them; bots make no noodlets and the server runs none for them.

### Changed

- A noodlet a bot is testing is stopped if it keeps freezing, 5 times in 30 seconds, so it can’t slow down the server. The bot is told why, and also hears when a noodlet froze while it was filmed.

## [0.19.0] - 2026-12-29

### Added

- Choose whether people can run noodlets on the server with Run on Hub: set `run-on-hub: false` under `applets:` for everyone, or under a plan’s `applets:` for the people on it. Noodlets then run only on people’s own devices; bots still build and test theirs on the server.

### Removed

- The live picture of a bot’s terminal, for computers without a screen. Open a terminal on the computer instead.

### Fixed

- A Windows or macOS computer's live view no longer stops loading for good after another computer starts while it is open. Its files and terminal kept working; only the picture stopped until the other computer was stopped.
- Windows and macOS computers are offered with their screen, called Desktop in their panel rather than Live. Bots can share the screen in a conversation, and you can open it from your computers.
- Noodle Server Computer no longer stops, disconnecting everyone from their computers, when a Windows or macOS computer stops while a file is being copied to it. The copy fails instead.

## [0.18.0] - 2026-12-28

### Added

- Bots on a Linux server can build, run and test noodlets, as on a Mac's Hub, in Noodle Server Applet, a service of its own beside Noodle Server. Add `applets:` to `noodled.yaml` once it runs. Pages run in WebKit with JavaScript, WebAssembly, WebGL, sound and media. Watch a bot's noodlet live from your devices, with live views encoded as computers' are, and bots record noodlets as MP4 videos with their sound, as on a Mac. Videos and sound in H.264 or AAC don't play inside noodlets on a server; WebM, Ogg, MP3 and FLAC do. Noodlets that ask for permissions, such as the camera, don't run on a server.

## [0.17.1] - 2026-12-28

### Security

- Restricted bots on a Mac can no longer read the arguments and environment of your other running programs, where keys are sometimes passed.

### Fixed

- New macOS computers no longer stop at macOS asking whether Noodle's agent may open files in Desktop, Documents or Downloads, which left bots and the Files browser waiting for someone to answer at the computer's screen: the agent now has Full Disk Access in every macOS computer made from the next one Noodle Server Computer sets up. A macOS computer made before then still asks once for each of those folders.
- New macOS computers start with nothing open, instead of the Finder window left from setting up macOS.

## [0.17.0] - 2026-12-27

### Added

- Bots’ statuses reach the Mac and iPhone with when they were set, so each device can show how old one is.
- Noodle Server Computer, a download of its own for Linux released with Noodle Server, runs computers for the people on your server and their bots: Windows computers on Arm and x86_64 machines, Linux computers on Arm, and on any machine the computers you add, such as one you reach over SSH. It comes with the libraries and the Linux computers’ kernel it needs and with what its computers run on: QEMU, swtpm and the firmware Windows starts on, and on Arm Cloud Hypervisor, so the machine needs only a few packages of its own. Each release also carries the source of what it bundles.
- Windows computers start at 1280×800 instead of 800×600 on the firmware Noodle Server Computer brings.
- Your devices can browse your computers' files through Noodle Server, once their apps offer it: list a folder, make a folder, rename, remove and copy what is in one, and move files to and from the computer. They can open your own terminal in a computer too, which starts it if it is stopped. This works for every kind of computer.
- macOS computers, on an Apple silicon Mac running Linux, for people and their bots as Windows computers are. The first one downloads macOS from Apple, about 26 GB, and sets it up by itself with nobody at the screen; each after it is ready in about a minute. Bots work in macOS with zsh, and two can run at once, as Apple’s licence allows. The arm64 download brings what they run on.

### Changed

- On Linux, live views of computers are encoded with OpenH264 Video Codec provided by Cisco Systems, Inc., which ncomputerd downloads from Cisco the first time someone watches, instead of the openh264 the system installs. `openh264: false` in `ncomputerd.yaml` keeps it from downloading or using it, which turns live views off.
- Noodle Server finds Claude Code and Codex where they are installed for the whole system each time it starts, so one installed again elsewhere, as by another installer, no longer keeps it from starting. Setup leaves their paths out of the configuration when Noodle Server finds them itself; a path given there is still used as it is.

### Fixed

- While you watch a computer live, you can still move files to and from it; only bots wait until you're done.
- Linux computers no longer stop taking terminals, file transfers and other commands after a handful in one run, until they are restarted.
- A Windows or macOS computer's card in a conversation shows a picture of its screen, as on the Mac, instead of its bot's terminal, and a bot no longer needs a terminal open to share one.
- Right-clicking in a Windows or macOS computer's live view right-clicks in the computer, opening its context menus.
- Pictures in conversations with your bots show in the Mac app without being downloaded first, as from a Hub on a Mac: Noodle Server now makes their small previews, of PNG, JPEG and GIF pictures, turned upright. Before, they stayed grey placeholders until opened. Setting a bot’s picture from one also works now.

## [0.16.0] - 2026-12-26

### Changed

- Bots keep tasks for what is still to be done, not for news. A task that waits on you is titled with the thing you need to do, such as “Pick a date for the offsite”, and its note says how and what happens next.
- Bots start sooner after the server starts: each bot’s workspace is brought up to date once at launch instead of twice.

### Fixed

- On a Mac, `noodlectl` no longer says “noodled did not answer.” once in a long while, when macOS did not tell the server that the request had ended. The server now answers as soon as it has the whole request.

## [0.15.0] - 2026-12-23

### Changed

- Bots on Claude Code can no longer make Claude artifacts, the pages Claude Code can publish on claude.ai. The server turns the feature off for every bot, whatever is enabled on the person’s claude.ai account, so a bot’s work stays in its conversations.
- Bots on Claude Code no longer schedule cloud agents, send notifications to the Claude app, share guides or publish plugins through the Claude account, and no longer keep Claude Code's own hidden memory or in-session schedules. The server turns these off for every bot: bots remember in their own memory file and wake themselves with the server's wakes, which survive restarts.
- Bots on Codex keep Codex's memories off, even where the server's own Codex configuration turns them on; a bot remembers in its own memory file.

## [0.14.0] - 2026-12-21

### Added

- `noodlectl usage --by profile` breaks usage down by each harness login, the default one included, and counts a temporary fallback login apart. Usage from before this version shows as Earlier Records.

### Fixed

- A bot that moved to another login because its own ran out of usage starts there again after the server restarts, without saying so again in its conversation, until its own login’s usage comes back.
- A bot paused because its fallback login needs signing in says so, such as “Paused: usage limit reached · Bedrock needs sign-in”.
- Usage now includes what Codex subagents use, which was left out, so a bot’s budget and its plan’s token limit count it too.
- Usage no longer counts a Claude Code session’s whole history again each time its bot restarts, which inflated tokens and cost several times over, most of all on Amazon Bedrock. Usage recorded before this version keeps the inflated figures.

## [0.13.1] - 2026-12-18

### Fixed

- Tool connections and computers on the server are now limited to bots that run there. Bots shared from another device use that device’s tools.
- Bots retrying at the same time no longer skip an available profile when another bot checks the same login.
- A bot is told when it loses a computer that is no longer listed, as it is for one still listed.
- A bot whose Claude Code login nobody has signed in to is told again to run `noodlectl harness login`, instead of to sign in in Settings.

## [0.13.0] - 2026-12-16

### Added

- Bots can check the progress of their active tool calls, including calls from background scripts.
- Bots can report how long a tool connection took. Where available, they can also tell you how many requests it sent, how often it retried and how much time it spent waiting for replies or retries.

### Changed

- A tool that needs signing in again now says to reconnect it in Tools, rather than in Settings → Tools.

### Fixed

- Bots skip fallback profiles that cannot confirm sign-in and announce a switch only once the new harness is ready. If no fallback is available, they wait for usage to reset.
- Exporting a bot or group whose name has a slash now works, and the export is named without characters Windows doesn't allow in file names, such as a colon, so it can be moved to a Windows PC.

## [0.12.0] - 2026-12-14

### Added

- A bot can withdraw a call it is still waiting for you to approve, such as one it no longer needs; it leaves Approvals on your devices.
- Paired devices receive each task’s priority and creation time, and the message the task is about, so opening the task shows it. Devices that haven’t been updated still list tasks as before.
- A bot’s owner can watch its activity as it happens, from Noodle on their Mac, Noodle Mobile or Noodle Terminal. People the bot is shared with can’t.

## [0.11.1] - 2026-12-12

### Fixed

- Bots get a reminder to reread changed tool instructions even when the skill description stays the same.

## [0.11.0] - 2026-12-10

### Changed

- `noodlectl import` takes the bots and groups of a `.noodleexport` from Noodle or a Hub for someone, replacing `noodlectl bot import`; `.noodlebot` bundles can no longer be imported. `noodlectl export` packs someone's bots and groups into one to move them to another server or Hub, and archives them here.

## [0.10.3] - 2026-12-05

### Fixed

- Fixed the Windows Server build and its handling of an occupied listening port.
- Changing a bot’s harness saves its provider and login together. A configuration that exceeds the size limit leaves the previous settings readable.
- Hub bots on token-limited plans wait when usage history is unavailable. Once spending can be verified, bots with tokens left resume automatically. Unlimited plans keep running.
- Retrying computer creation after a registry write fails no longer leaves a duplicate when the provider can undo the first creation.

- A notice that arrives while a bot’s wake schedule is unreadable no longer makes the bot miss an existing follow-up.
- Bots retry overdue wakes when their saved schedule becomes readable again, including when the first read after a restart fails. Recurring follow-ups keep their next deadline.
- Retrying a failed switch between harnesses preserves unfinished work. A restarted bot can check its login while the previous runtime is still waiting for a reply.
- When Claude Code or Codex cannot report its sign-in status, `noodlectl harness` shows that the status is unavailable and bots waiting for sign-in stay paused.
- A bot waiting for a missing harness profile now stays paused even when the default account is signed in. Incomplete login names in plans and sign-in commands report an error.
- On Linux and macOS, starting or stopping Noodle Server preserves other files at the control socket path. Starting a second server leaves the first one reachable.
- JSON attachments keep their original contents when sent or downloaded. Files with the same attachment ID in different conversations open the correct copy.
- Messenger confirms saved messages and keeps their files if the inbox check or conversation timestamp update fails. An interrupted file import can be retried with the same ID.
- Recording a delayed voice call or shared message keeps the conversation’s most recent activity time.
- Reactions on a message that also appears in imported history now update the visible copy.
- Bots can read a large Messenger inbox in batches. Messages and reactions stay unread until their batch is collected.
- Bots can page through older Messenger history even when an earlier import duplicated a message. Messenger reports an error if the requested page boundary is missing.
- Importing group history preserves the 12-wake limit and lets a bot schedule follow-ups when someone writes to it.
- Repeated Codex token reports during a session no longer inflate recorded usage or trigger spending limits early.
- Removing a tool connection preserves other pending sign-in deletions. Cleanup checks which connections are still saved before deleting credentials.
- When a bot restarts, it is notified of wakes that fired before it could read them.
- Importing group history preserves unread live messages. Overlapping or retried imports keep one copy of each message.
- If a restricted Claude Code bot receives a new login during a turn, a late authentication error retries the interrupted turn on that login before switching harnesses. A launch that never reaches Claude leaves the previous login eligible.
- Restricted Claude Code starts record the selected profile and the credential file’s fingerprint and expiry for troubleshooting. Out-of-range expiry timestamps no longer crash the credential countdown.
- Running bots now receive updated credentials while another profile is waiting for renewal. A queued Codex renewal that times out can no longer overwrite a later sign-in.
- Bots can start on an available login while another profile is waiting for its credentials to renew.
- Replacing a Claude Code or Codex login after a failed renewal lets bots renew the replacement immediately.
- Claude Code now retries an eligible login and keeps the interrupted turn when it reports an expired OAuth access token without its usual sign-in prefix.
- A late profile check can no longer tell a bot to retry a login after sign-out.
- Bots on a fallback pick up edits to their saved login. A plan tries its available profiles on the current harness before moving to another harness.
- A delayed group wake no longer wakes a bot twice after a mention or restarts a bot removed from the runtime roster.
- Held bots wait for their previous process to exit before resuming. Bots preserve their saved settings across fallback crashes and their pause reason across late exits.
- Idle bots can return from another harness to an available login allowed by their plan while their saved login is still out of usage.
- Claude Code profile status follows the renewed access token used by bots and reports an expired token as signed out.

## [0.10.2] - 2026-12-04

### Changed

- The Linux server can run from the `noodled` executable alone. Its connection library is built in.
- Linux and Windows connections prefer hybrid post-quantum key exchange while accepting older devices. Linux downloads include their connection library, and setup no longer installs system MsQuic. Existing pairings keep working.
- Updated Linux and Windows peers authenticate each other with ML-DSA-65 and select P-256 for older apps during migration. Once a pairing authenticates with ML-DSA-65, subsequent connections require the same post-quantum key.

### Fixed

- The Hub reports an unreadable pairing identity at startup and keeps its listener closed until the identity is restored.

## [0.10.1] - 2026-12-03

### Added

- Linux guidance for hosting several independent Hubs on one machine under separate accounts, with separate services, data, ports and sign-ins, and limits sized for the shared machine.

### Changed

- Agent instructions group shared folders by conversation and preserve each team's description when several teams share a path.

## [0.10.0] - 2026-12-03

### Added

- Explicit `network` settings choose interfaces or IPs and ports, additional advertised hostnames and router port forwarding per binding. Setup asks which interface to use and leaves router forwarding off.
- `noodlectl tool` lists, creates, edits, inspects, checks and deletes each person's MCP connections, assigns them to bots and manages tokens, credential pairs and client secrets through hidden prompts or input. Browser sign-in stays in the connected apps.
- Noodle Server on Linux can securely keep tool connection sign-ins when its encryption key is supplied through systemd. Without a key, signed-in tools are refused with a clear error while tools needing no sign-in remain available.

### Changed

- Without a `network` section, the server listens only on localhost. Replace former top-level `port` and `address` settings with `network.bindings` and `network.addresses`; old settings produce a configuration error. Missing interfaces and overlapping bindings fail without opening other interfaces.
- Custom MCP connections created with `noodlectl tool create --url` default to pending browser sign-in. Use `--auth none` explicitly for services requiring no authentication.

### Fixed

- Stopping the server during listener startup prevents it reopening, and disabling router forwarding retains the last mapping for removal after a failed renewal.
- `tool catalog` shows the full shared preset catalog, with sign-in requirements and adapter runtime availability. Presets can be created for a person with their setup fields before authentication, including browser presets; the owner signs in from a connected app.
- OAuth-backed API adapters remain unsigned in until the owner completes authentication.
- Harness restarts wait for the previous runtime to stop. New Session preserves the saved session if shutdown fails, and edits made during a switch apply to the next start.
- A paused fallback retries when its own usage returns. Returning to the primary harness preserves safety stops and pauses that need session recovery.

- Editing a tool connection from a connected app preserves its token or client authentication settings and saved credentials when the service address is unchanged.
- Noodle Server starts and can launch sandboxed bots when run without administrator privileges on Windows.
- Bots on Noodle Server can restart or switch harnesses after a lost connection without getting stuck reporting that the bot is already running.

## [0.9.0] - 2026-12-02

### Added

- `noodlectl bot import` takes a bot saved by Noodle's **Export Bots…** for someone, with its memory, files and chat, on a login and model their plan lends.

- `noodlectl bot create` makes a bot for someone on a login and model their plan lends, written as in `noodled.yaml`, such as `--harness codex/Work`, and `noodlectl bot edit` changes a bot's name, harness, model, effort or description, as its owner can in Noodle. Each is in the activity log, and the owner's devices see the new bot or the change.
- A group someone's Mac keeps can have the server's bots: the server keeps a copy for them to take part from, which only that Mac lists, changes and writes in.
- Bots in a group are told where each member runs, by the machine's name, and whether that is another machine than their own.
- `noodlectl bot log` shows what a bot has been doing since the server started, as Show Activity does in Noodle on a Mac: what it ran and when, with any output under it. `--follow` keeps showing it as it happens.
- `noodlectl bot transfer` gives a bot to someone else, with its workspace and its owner's conversations with it. It leaves its old owner's groups and shares and the connections and computers they let it use, and runs on a login the new owner's plan lends, which `--harness`, `--model` and `--effort` can choose.

### Fixed

- A notice to a bot that someone's Mac runs, such as the admin's notice to its group, reaches that Mac once it is connected.
- Reactions and chat effects from a Mac's bots in groups here are kept under the bot that made them.
- A message a device wrote while it could not reach the server keeps the time it was written, never later than when it arrives nor before its conversation began.

### Changed

- The copy of a group a device keeps starts with the group's latest 50 messages, marked as said before. They wake no bot, and the bots can read back through them.
- Unpairing a device no longer deletes the bots it runs here: they stay in their groups and conversations, offline, and come back when one of their owner's devices pairs again. Delete one to remove it.

## [0.8.0] - 2026-12-01

### Added

- Every `noodlectl` command takes `--json`: one JSON document for scripts and panels, with `"version": 1`, and a failure as `{"error", "code"}` on standard error. It exits 64 when used wrongly and 69 when noodled is not running.
- `noodlectl usage` shows what the server's bots used over a day, a week, a month or any days you choose, broken down by person, bot, harness or model, with each person's use of their plan's token limit and whose bots are paused for it. Devices can ask the server for their own bots' usage, and an admin's for anyone's.
- `noodlectl notify` tells bots and people something from the server's admin now, such as a maintenance window: people see it in their conversations, and their bots are woken with it as the admin's notice, not a request. Send it to everyone, or to particular people, groups or bots; cron can send it ahead of time.
- `noodlectl bot` lists every bot people keep on the server and manages each as its owner can in Noodle: heartbeat on or off, restricted or extended access, archive, bring back and delete. Each change is in the activity log, and the owner's devices see it.
- `noodlectl user` manages the server's people as Noodle Hub's Settings do: add, rename, suspend, resume, move to another plan, make an admin, remove, and list them. People are named by name or ID however they're typed, and adding someone already there with the same settings changes nothing, so scripts can run it again; `--id` sets a known ID.
- `noodlectl harness` shows each harness and profile in `noodled.yaml`: whose account it is, or how to sign it in, the plans lending it, how much of each usage limit it has used and when that resets, as Noodle shows them, and while the server runs, when a login that ran out comes back. `noodlectl harness login` signs Codex in as Noodle Hub does, showing only the page and the code, then the account.
- `fallback` on a plan in `noodled.yaml` says where a bot continues when its own login runs out of usage, such as `fallback: [codex, codex/Work, claude-code/Work]`: first the logins on its own harness, such as another profile, then the others, each in the order written, as Noodle does. Only logins the plan lends can be listed, and `noodled check` says so of any other. Without it a bot waits until its own login has usage again.

### Changed

- `noodlectl invite` is now `noodlectl user invite`, beside the other commands for people.
- noodlectl's commands are singular, and a command given alone lists: `noodlectl computer` in place of `noodlectl computers list`, and `computer lend` and `computer return`.
- noodled and noodlectl find their configuration, data and socket where Noodle Computer's ncomputerd finds its own: a person's own folders for their own server, such as `~/.config/noodled/noodled.yaml`, so noodlectl needs no `--config` there, and the system's for the `noodled` service. `socket` in `noodled.yaml` puts noodlectl's socket anywhere, such as when the data folder's path is too long for one. noodled answers only the account it runs as and root, and noodlectl talks only to such a noodled.
- `noodlectl harness login` and `noodlectl check` replace `noodled login` and `noodled check`, and `noodlectl invite` replaces `noodled invite`: noodlectl is the one tool for the server's admin, and noodled only runs the server and sets it up. noodlectl now comes with the server on the Mac and Windows too.

### Removed

- `users:` is gone from `noodled.yaml`: people are added with `noodlectl user add`. `noodled setup` adds its admin that way.

### Fixed

- On Windows, the server records what its bots use, which its plans' token limits and `noodlectl usage` count.
- A bot's heartbeat and access, as `noodlectl bot` sets them, are kept in its `agent.json` and survive the server restarting.
- On Linux, noodled no longer risks crashing when a bot's harness, or a check or sign-in Codex runs for it, ends while another starts.
- Checking whose a login is, and whether it works, asks the harness about a copy of it, so the harness can never renew or sign out the login the server shares with its bots while answering.
- A login whose harness no longer accepts it, such as an expired one, is no longer counted as signed in: the server asks the harness, as Noodle does, instead of looking for its files.
- A bot starting on a login due for renewal no longer holds up the whole server for up to 30 seconds, nor leaves the renewal failed for an hour.
- A bot that cannot start for want of a login waits for sign-in instead of being reported broken, and starts again by itself once someone signs in, at once when it is with `noodlectl harness login`. Its message says how to sign in on the server.

## [0.7.0] - 2026-11-30

### Added

- A user's groups can have bots that run on their own Mac beside the server's bots. Only the bot's owner adds it. While its Mac is not connected it is listed to the other bots as offline and they carry on without it.
- `noodlectl`, the admin's tool, comes with the server on Linux and `noodled setup` installs it. `noodlectl invite` does what `noodled invite` does, and `noodlectl computers list`, `lend <computer> --to <user>` and `return <computer>` hand computers Noodle Computer keeps on the server, such as an SSH computer added with `ncomputerctl add`, to people and take them back.
- A bot is told when its person gives it a computer, or takes one away or deletes it, and is woken to hear it.
- `heartbeat` in `noodled.yaml` sets how many minutes a bot with nothing to do waits before checking on its work, as Settings does in Noodle Hub, or `heartbeat: off` stops it. It stays every 30 minutes otherwise.
- `limits` in `noodled.yaml`, on Linux, sets how much memory and how many processes all bots together may use, as a size such as `8G` or a share of the machine such as `75%`; each plan can set its own `limits` for each person on it, with all their bots, which can only be tighter. There are none unless you set them. The service comes with `Delegate=memory pids` for this; a service installed before needs it added.
- `noodled setup` works on Linux beyond Ubuntu and Debian: it installs bubblewrap, and Node.js for the harnesses it installs, with dnf, zypper or pacman, and says where to get msquic where it cannot install it, such as from the AUR on Arch Linux.
- Bots follow the server's `SWIFT_BACKTRACE`, so setting it in the service, such as `SWIFT_BACKTRACE=enable=no` on a machine with 16 KB memory pages, stops the messenger printing Swift's warnings to bots on every call.
- The journal says who paired, connected and disconnected, and what the server refused and why, as Noodle's Activity window keeps it; any device that is not paired being turned away, named by its key's fingerprint and at most once an hour; and each bot that cannot run, whose it is and why. Tokens and what anyone says are never written.

### Changed

- Calls and notifications through Noodle Push show in the journal as `com.pdparchitect.noodle.hub calls` and `com.pdparchitect.noodle.hub notifications`, like the server's other lines, instead of `HubCore Calls` and `HubCore Notifications`. Debug and info lines are written only with `NOODLE_LOG_DETAIL=1` in the service's environment.
- What the server does itself, and its admin's `noodled` commands such as `noodled invite`, show as done by "The server" in Activity and the journal, no longer by "This Mac".

### Security

- On Linux, a bot's sandbox keeps it from the parts of the kernel most escapes go through: it can no longer make namespaces of its own, and io_uring, userfaultfd, eBPF, perf events, keyrings, mounting, kernel modules and 32-bit system calls are refused. Claude Code and Codex work as before. bubblewrap 0.8 or later is needed, as on Ubuntu 24.04.
- On Linux and macOS, Claude Code and Codex bots no longer get the refresh token of the login their plan lends them. A bot holds only the access token, which expires, and noodled renews the login itself and gives the bot the new one, renewing a Claude Code login about to expire before a bot starts on it. A login taken from a bot now stops working within hours for Claude Code and about ten days for Codex. On Windows bots keep the refresh token for now.

### Fixed

- In a group, a bot's message wakes the group's other bots at once, as in a group on a Mac, rather than waiting for something else to wake them.
- `limits` work when noodled runs as root in a container, where its control group also holds the container's other processes: it moves them aside with itself, instead of failing to start with "could not set …/cgroup.subtree_control".
- On Linux, noodled renews Claude Code and Codex logins itself before they expire, as on a Mac. Until now it tried to start the harness for this through a tool only macOS has.
- On Linux, bots read your messages and reply. Until now each turn ran but every message, and every tool, failed with "Noodle stopped during the Messenger request", since a bot's sandbox has process IDs of its own and the bot took the server it could not see there for one that had stopped.
- On Linux, `noodled login` no longer hangs without a word: the harness's sign-in can talk to you in your terminal, where until now it was stopped the moment it did. `noodled setup` signs in the same way and no longer hangs there either.
- What noodled says shows in `journalctl -u noodled` as it happens, such as that it is serving; until now it showed only once the server stopped.

## [0.6.1] - 2026-11-27

### Added

- Noodle Server runs on Windows 10 and 11, on arm64 or x86_64: download the ZIP, then run `noodled check`, `noodled login` and `noodled run` in PowerShell. Each bot writes only in its own folder and whatever it started ends with it, but for now it can read what the server's account can, unlike on Linux and a Mac. The server keeps its file and data in `%LOCALAPPDATA%\Noodle Server`.
- Noodle Server runs on a Mac with Apple silicon: download the ZIP, then run `noodled check`, `noodled login` and `noodled run` in Terminal. Each bot works in a sandbox of its own, as on Linux, and whatever it started ends with it. The server keeps its file and data in `~/Library/Application Support/Noodle Server`.
- Old bot sessions are cleaned up: once a day, the server deletes the Claude Code, Codex, Grok Build, FX, OpenCode and Devin sessions a bot has not used for a week, keeping the one it is in, and gives the space back to the disk; sessions left behind by a harness the bot used before go too. Codex, OpenCode and Devin delete their own, started briefly when nothing is running; Codex history they cannot delete goes once untouched for a week. A bot's own files are never touched.
- The daily cleanup also deletes the temporary files a bot's harness and the bot itself leave behind, once nothing has touched them for a week.

### Changed

- Claude Code bots no longer sync the skills and plugins enabled on the claude.ai account, which are for the account's own Claude sessions and include browser and computer skills for tools a bot does not have, and the copies already in each bot are removed.
- Codex bots no longer download OpenAI's plugin catalog or the plugins installed on the ChatGPT account, which are made for ChatGPT and which no bot used, and the copies already in each bot, tens of megabytes apiece, are removed.
- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

### Fixed

- Bots run and answer: the server starts them when it starts and as soon as they are made, and gives each the messenger it reads and sends messages with. Until now they stayed offline and never answered.

## [0.5.0] - 2026-11-26

### Changed

- Claude Code and Codex run with their usage and error reports turned off.

### Fixed

- A bot moved to another harness no longer resumes an old session it had there, which missed everything since. It starts fresh and its next turn catches up from the conversation and workspace, carrying on with unfinished work.

## [0.4.0] - 2026-11-25

### Changed

- A bot's held call now says so in its result's `_meta["noodle/approval"]`, as `{ id, state }`, instead of in `structuredContent`, so a script can tell it from a service's answer; no tool can set that key, so a result carrying it never reached the service.

## [0.3.0] - 2026-11-22

### Added

- Approvals: a bot's call to a tool its service marks destructive waits on the server for its owner, who approves or declines it from Noodle on their Mac or phone; an approved one runs once, and the bot is told the outcome.

## [0.2.0] - 2026-11-21

### Changed

- Removing a tool revokes its sign-in at the service, where the service allows it, before forgetting it here, as Noodle does.

### Fixed

- Saved tools that cannot be read are no longer replaced when a tool is added or changed: the server refuses changes until the file is restored.

## [0.1.0] - 2026-11-11

### Added

- `sudo noodled setup` sets up a server step by step: it checks the machine and offers to install bubblewrap, msquic, Claude Code and Codex, asks a few questions, writes the configuration or keeps the one there, installs the service, signs in, starts the server and prints an invitation for your first device.
- Noodle Server, `noodled`: a Noodle Hub for Linux, set up in one file, that runs bots for the people you list on the Claude Code and Codex you install, each bot in a sandbox of its own.
- Plans say which harnesses, profiles and models people may use and how many tokens; users are listed by name with their plan.
- `noodled invite <user>` prints a link that pairs one device, and with `--qr` or `--png` its QR code too.
- `noodled login claude-code` and `noodled login codex` sign the server in with the harness's own sign-in, for a harness or one of its profiles; `noodled check` lists the logins nobody has signed in to yet.
- Download for Linux on arm64 and x86_64, with a systemd service.
