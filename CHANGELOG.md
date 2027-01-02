# Changelog

All notable changes to Noodle are documented here, following
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.127.0] - 2027-01-02

### Added

- On Windows, press Ctrl+Alt+Space in any app to find a bot or group. Open its chat over your work, or type @, its name and a message to send one without leaving the app. Change the keys or turn them off in Settings under Keybindings, which also says when another program uses them.
- On Windows, see what a bot has been doing, line by line as it works: choose Activity in its profile, or right-click it and choose Show Activity. Works for bots on this PC and your own bots on a Hub.
- On Windows, New Bot leaves out a Hub whose plan for you has no harness, and an admin sees No Harness beside such a plan in Settings under Hub.

### Fixed

- On Windows, right-click a call a bot holds for your approval and choose Review… to see all of it before you decide. It also says how many values the call has, and shows empty values and characters you can’t see.
- On Windows, opening an approval from the list no longer risks closing Noodle.
- On Mac, a chat no longer opens blank when its newest messages have pictures or cards that are still loading.
- On Mac, the sidebar stays smooth while bots work, and the whole window keeps up better when messages arrive in many chats.
- On Mac, the sidebar shows that a bot is working on its selected row, too.
- On Mac, what you write to a bot on a Hub while the Mac is offline comes after what was said meanwhile, as on your other devices.
- On Mac, the share button on a noodlet’s card is easy to see on any picture.
- On Mac, sharing a noodlet with a Hub that can’t be reached says so, instead of asking you to update the Hub.
- On Windows, Copy under a voice message’s transcript and Reset in a bot’s budget do what they say. So do Viewed, Hide viewed and the file filter in a patch, and Source in a Markdown document.
- On Windows, quitting Noodle no longer makes it forget when bots last had a heartbeat or which logins have run out of usage.
- When another program has the port this Mac or PC serves your devices on, Settings now says so and which port is used meanwhile. At the next start, it returns to the usual port if it’s free. Devices that only know the other port still find it.
- On Windows, a bot no longer seems to be working, with a Stop button, while its Hub can’t be reached.
- On Windows, when an update is ready to install, its window comes back in front of Noodle, without interrupting what you type.
- On Mac and iPhone, a notification of a call that waits for you shows its input exactly as it will run, and has Approve only when all of it fits. Open a longer one to read and decide.
- On Mac and iPhone, Approve All is there only when the list shows each of the calls in full, and a call you open says how many values it has. On Mac, it shows every line of each value to its end, and Return no longer approves.

## [0.126.0] - 2027-01-02

### Added

- On Windows, choose when a group archives in New Group or Group Info. Click Keep Longer on the chat reminder to extend or cancel the deadline.
- On Mac, when a noodlet asks for permission, you can also answer on an iPhone that reaches the bot only through a Hub you share it on. Turn it on for a Hub you trust in Settings. Nobody you share the bot with sees the question.
- Once a day, an idle bot looks through its tasks that haven't changed for two days, and finishes or drops the ones that no longer hold. Choose how often in Settings under Bots, or turn it off.
- On Mac and Windows, choose Hide Suspended Bots in the list menu to move bots and groups you have suspended into a Suspended section. They come back when they have a new message, and search still finds them.
- On Windows, open Connection Details from a Hub’s menu in Settings to see how Noodle reaches the Hub, or the likely reason why it can’t. Copy a report without addresses or names to ask for help.
- On Windows, advice for a Hub that can’t be reached takes into account whether the PC is offline or connected to Tailscale.
- On Windows, suspend every bot in a group at once: right-click the group, choose Suspend All Bots in Group, then how long. Unsuspend All Bots in Group lets them continue.

### Fixed

- The date a group archives itself is easy to read in the chat.
- On Mac, Unsuspend, Kick and Sign In over a chat stay readable in a narrow window.
- A bot paused because its usage ran out now says when its harness needs you to sign in, on all your devices. After you sign in, it continues, or shows again when its usage returns.
- Noodle stays responsive when you have many bots and chats. On Windows, the app no longer freezes after each message, and chats open faster. On Mac, the sidebar keeps up better while messages arrive and bots work.
- On Windows, the status of a suspended bot on a Hub shows in gray instead of red.

## [0.125.0] - 2027-01-02

### Added

- Open shared noodlets in a Windows window and save progress on the Hub. Choose whether each shared copy can use the internet and change your choice in Settings under Permissions.
- On Mac, drag a bot from its chat onto your desktop or use the picker to line up bots on the right edge of your screen. Hover over its circle to peek at the latest message or click to reply. Noodle remembers where you put each circle.
- On Mac and Windows, open a bot’s profile to see your groups with that bot, most recent first. On Mac, you can also open the profile from Group Info or Library.
- On Mac, choose when a group archives in New Group or Group Info. Click Keep Longer on the chat reminder to extend or cancel the deadline.

### Changed

- On Mac, a noodlet someone shared with you asks before it uses the internet for the first time. Change your choice in Settings under Permissions.
- On Windows, pictures and files from a Hub open right away and load in their own window. Done stops the download and Try Again restarts it if it fails.

### Fixed

- On Windows, the app no longer pauses for each new message or status when you have many chats.
- Unsent messages are removed when you leave their Hub, and 90 days after their chat is gone.

## [0.124.0] - 2027-01-02

### Added

- React to separate parts of a message on Mac and Windows. Bots receive the words or attachment you reacted to, and can react to individual parts too. Existing reactions stay on the whole message.
- On Mac and iPhone, share a noodlet from Library or its chat card with everyone or selected people on a Hub. Choose whether to include shared data, update the code later or stop sharing.
- On Windows, share noodlet files from Library. New copies start with empty data. Share the original again to update it or manage access from the shared copy. Shared copies open on Mac, iPhone and iPad.

### Changed

- Creating a bot or group opens its chat with the message field ready. On Mac, if the Hub can’t assign a tool, the new chat shows the error.

### Fixed

- On Mac and Windows, unsent messages and files still on disk stay with their local or Hub conversation after quitting or updating.
- On Windows, reactions on older messages now catch up when you reconnect to your Hub.
- Reactions you add on Mac now reach bots on a paired Hub, including reactions you made while offline.

## [0.123.0] - 2027-01-01

### Added

- On Windows, Noodle can add the text of your voice messages, turned into words on your own PC. It asks first and downloads a 148 MB speech model once. Change it any time in Settings > Conversation.
- A bot can ask to use a tool in chat. Choose an existing connection, sign in to another account or select Not Now. Only the bot’s owner sees the choices.
- A shared noodlet can keep your own settings and progress alongside data everyone can change.
- Someone watching a noodlet live through a shared Hub gets their own page, with the same personal saves as on their phone. After a dropped connection the page stays ready for two minutes.
- Open noodlets can refresh when their data changes on the Hub or another device, and catch up after reconnecting.
- Paired devices can find a Hub after its internet address changes. The address is encrypted for each device and goes through Noodle Push. Turn off “Find This Hub Through Noodle Push” in Hub settings to use direct addresses alone.

### Changed

- Library keeps its last list while Applet restarts.

### Fixed

- Opening a noodlet while another device checks for updates no longer causes an unnecessary full download.

## [0.122.0] - 2027-01-01

### Added

- When a bot opens a noodlet, its owner can answer the permission question in the bot’s chat on an iPhone or iPad paired directly with this Mac.
- A phone updates a noodlet it already has by downloading only what changed, not the whole noodlet again.
- Home Screen widgets on a paired iPhone show which bots are working and which are waiting for you.
- See which bots use a computer or browser in Hub settings and when choosing one for a bot. The first three pictures appear together, with a count for the rest.
- On Windows, computers and browsers show pictures of the bots that use them. Narrator reads their names.
- Paste plain text into a live computer, browser or noodlet with ⌘V or Edit → Paste, also on a Noodle Server. Your clipboard is read only when you paste, and Noodle tells you if a paste fails. Each paste takes up to 160 KiB.
- On Windows, press Ctrl+V or choose Paste to send text to a supported live desktop. Your clipboard stays private until you paste.

### Changed

- In Play, the Noodle logo sits beside the tabs. Press the controller’s shoulder buttons to switch categories and return to the last card you chose in each.
- New games use the buttons of a standard controller by default: A, B, X and Y, then the shoulder buttons and triggers.
- Noodle tries the Hub address that worked best lately first, and looks for another way when the current one stops answering.

### Fixed

- Bots can keep working while a noodlet waits for permission. They hear the answer later, and Stop withdraws the question.
- Moving back up to the first row or the tabs in Play brings the whole top row into view.
- After sleep or a change of network, Noodle reconnects to each Hub by itself, so one that’s off no longer holds up the others. What you were just sending still goes out, once.

## [0.121.0] - 2027-01-01

### Added

- Activity shows the model a bot is running on, as its harness reports it, and logs a line when it changes.
- Point to a noodlet card in a conversation to play its silent preview. Move away to return to the picture.
- Drag folders from Finder onto the Folders sheet to add several at once.
- In Windows Hub chats, rest the pointer on a noodlet card to see a silent preview. Turning off Windows animations keeps the picture still.
- On Windows, click a noodlet card in a Hub conversation to open it live.

### Changed

- Play hides shelf hints when a controller is connected or after four seconds. On Mac, move the pointer to the bottom to bring them back. VoiceOver keeps them visible.
- When Play opens, the Noodle logo writes itself over the loading shelves. Press a key, click or use the controller to skip it. Reduce Motion skips it automatically.
- On Mac, Play shows only games and other noodlets with controller support. Switch categories using the tabs, which appear only when there’s more than one category. Games without controller support still open from the Library.
- Select or point to a game in the Library to see if it lacks controller support. If the bot that made the game can answer, right-click the card and choose Ask for Controller Support to prepare an editable message.
- If a noodlet finds no Bluetooth devices after ten seconds, the picker suggests what to check and keeps looking.
- On Mac and Windows, a bot’s request for a file, password or key stands out in purple until you answer or the request ends.
- In Edit Bot, one Sharing row shows the total across Hubs. Choose a Hub to see its people.

### Fixed

- On Windows, changes to spaces and pins now retry in order if Windows briefly denies access to the file. The window stays responsive while saving.
- Activity now shows a Hub bot’s temporary login until the bot returns to its own.
- Usage now counts tokens under the model a bot really ran on, also when Codex switches models during a turn or a harness runs another model than the one you chose.
- On Mac, model downloads double-check free space when macOS reports zero, so they can start when there is enough room.

## [0.120.0] - 2026-12-31

### Added

- On Mac, the Library shows how many items you’re viewing. Switch spaces beside Search, even inside a category.
- On Windows, choose the microphone beside the message box to record, listen back and send a voice message to a local or Hub conversation. Your typed draft stays in the message box. If the microphone disconnects, you can still review and send what was recorded.
- On Windows, right-click the icon in New Bot or Edit Bot to copy it, save it as a PNG, or paste a picture.
- Run `messenger --version` to see the version and build that came with the app.
- On Mac, type `:` and a name in a message or comment to find an emoji. Press Return or Tab to choose it, or type the whole name, like `:smile:`. The `@` list also narrows as you type.
- On Windows, type `:` and a name in a message to find an emoji. Press Enter or Tab to choose it, or type the full name with both colons, like `:smile:`.

### Fixed

- On Mac, you can move a floating conversation by its title or toolbar again. Clicks in it no longer start pointing, only the crosshair does.
- On Mac, pointing at one of Noodle’s own windows can no longer crash Noodle.
- On Windows, clicking a pinned conversation opens it again. Dragging a pin still changes its place in the sidebar.
- On Windows, Ctrl+K shows the full height of both lines in each result when you increase the text size.
- On Mac, Play and the Library show the picture that came with a local noodlet when Applet has no saved preview. Conversation cards can still ask Quick Look for a thumbnail if both pictures are missing.

## [0.119.0] - 2026-12-31

### Added

- In a floating conversation on Mac, drag the pointer to outline a place on the screen. A curved arrow stops at the outline so you can still read the text inside. You can also click the crosshair, then click the place. Use it to add another place after opening the conversation with ⌘⌘. Review the marked picture, add a comment and press Return to attach it. The preview tells you when the field’s text goes with it and when bots can fill the field for 15 minutes after sending.
- On Windows, computer cards in the Library show the last screen the Hub has, even when the computer is off.
- On Windows, right-click a bot or group and choose **Poke** to ask how it’s going. A private file the bot still has open after one use now has **Remove** on its card.
- In the Windows command palette (Ctrl+K), press Tab to finish the selected name. Start with `@` or `#` to write a message after it.
- On Windows, use an Xbox or compatible controller to play a game streamed from a Hub. Only the active game window receives input.
- In Choose Conversation on Mac, press Tab to finish the selected name. With `@` or `#`, type your message after it. Return still opens the conversation straight away when there’s no message.
- On Windows, press **Ctrl+Alt+L** or choose **Open Library Window** in the sidebar menu to browse the current space without leaving your conversation. Press **Ctrl+F** there to search all its noodlets, computers and browsers.
- Choose **Window → Library** (**⌥⌘L**) to see your noodlets, computers and browsers in a window of their own: each category a row of cards, with a search over all of them and your spaces to switch between. Use the arrow keys and Return to choose and open cards, including on category pages and in search results. As you move, the window scrolls to keep the focused card clear of the edges. If a card disappears, focus moves to a nearby card. VoiceOver names the kind of card.
- On Mac, choose **Window → Play** to browse games and other noodlets from this Mac and your Hubs full screen. Saved titles appear immediately while each library updates. Rest on a tile to watch its preview when available. Use a controller, the keyboard or the mouse. Press View on Xbox or Create on DualSense to return to the same tile. Press Esc on the keyboard. If the game uses Esc for its own menu, hold Esc for one second. While a game loads, Esc, B or Menu cancels the launch.
- On Windows, choose Show Library from the sidebar menu to browse your joined Hubs’ noodlets, computers and browsers by category. Find them in sidebar search or Ctrl+K and open them live, even with the Library hidden.
- On Windows, find Hub computers in sidebar search or with Ctrl+K and `!`. Pin them beside chats from search or Computers. In All and your own spaces, drag pins to reorder them or choose Move Up or Move Down from their menu. If a Hub is offline when you first edit pins in All, its old pins appear when it loads.

### Changed

- Private shares now end after one use, one hour or one day. You can still remove them early. Anything shared without an end now expires one day after you first open the updated app or start the updated Hub.
- On Windows, Noodle hides computer and noodlet cards that your Hub or plan turns off and leaves that Hub out of Computers when computers are off.

### Fixed

- On Windows, a live Hub view can recover if it misses the first picture. Triple-clicks also reach the remote app.
- On Windows, Files now shows “1 item” when only one entry is visible.
- On Windows, hover over a pinned Library item to read its full name. Screen readers now announce the item type once.
- Transfer and model download amounts keep their decimal places and stay aligned as they grow, including when switching from MB to GB.
- Files shows when a Hub is still copying to or from a computer. With an updated Hub, copies that take over two minutes can finish or be cancelled.
- If Spotlight can’t update the bots and groups it finds, Noodle tries again after 30 seconds.
- Your own keyboard shortcuts all stay when a new version adds a shortcut whose key you already use. The new one starts without a key.
- On Windows, opening a chat from the command palette no longer briefly replaces sidebar pictures with initials.
- On Windows, the attachment and send buttons line up with the message box and have equal spacing.

## [0.118.0] - 2026-12-31

### Added

- The Library has a Private category for noodlets marked private.
- Poke a bot to hear how it is getting on: right-click it, or a group, in the sidebar and choose **Poke**. It answers in a few lines, without you typing anything.
- A computer’s card in the Library shows what was last on its screen, also while the computer is off. For one kept on a Hub, the Hub needs its next version too.
- Right-click a bot’s icon while you edit the bot to copy it or save it as a PNG. In the Bot Icon window you can paste a picture there too.

### Changed

- The Library in the sidebar looks like your bots and groups: large icons when the sidebar shows icons, and rows that name what you opened last in a list.
- A bot you tell to keep something you shared privately keeps a copy in its own workspace. Only you can tell it to, not a guest or another bot.

### Fixed

- In Choose Conversation and the command palette (⌘K), a message to an archived or suspended bot no longer goes to another bot whose name it starts with.
- Something you share privately is shared once, also when the connection drops and you try again.
- A file shared for one use that the bot still has open says so on its card, and you can remove it.
- Files from private shares that a stopped command left behind are deleted.
- Typing no longer stalls when a bot on a Noodle Hub changes its status or its tasks. Noodle read every conversation again each time; it now updates only that bot, and reads only the conversations that changed.
- A message that arrives just as a Hub’s bots or groups change shows as unread and notifies you, as any other does.
- Noodle no longer reads the whole conversation of every bot you share on a Noodle Hub each second. It reads one only when it changes, without holding up the window, and picks up messages and reactions with far less reading after your Mac was away.
- A file you send a bot no longer takes its space on disk a second time, or is written a second time, until the bot changes its copy.
- Far less is written to your disk. A new message is added to the end of its conversation, which was read and written again in full for each one, megabytes in a long one, and bots’ instructions are written only when they change.

## [0.117.0] - 2026-12-30

### Added

- Library in the sidebar: your noodlets by category, with the ones you opened last under Recent, then your computers and browsers, from this Mac and from your Hubs. Click a line to see them as cards, search them and open one. A noodlet’s card shows its preview, and plays its preview video when you rest the pointer on it; the small picture beside a name opens that bot’s profile. It follows the space you are in: a Hub’s space shows what that Hub keeps, and a space of your own what its bots made or use. Turn it on with View → Sidebar → Show Library. Categories, Recent and preview videos need the next version of Noodle Applet.
- Your noodlets, computers and browsers are in the command palette (⌘K), where ! lists only them, and in the sidebar’s search, whether or not the Library is shown.
- Pin noodlets, computers and browsers beside your bots and groups: choose Pin from the menu of a card in the Library or of something you searched for. A click on the pin opens it.
- Drag your pins in the sidebar to put them in the order you want, in the list or as icons. All, each Hub’s space and each space of your own keep their own order.
- Send a message from the command palette (⌘K): type @, a bot’s name and your message, such as @James have a look, then Return. It goes to that bot and the conversation opens. # does the same for a group.
- Send a message from any app: press ⌃⌥Space (Choose Conversation), type @, a bot’s name and your message, such as @James have a look, then Return. It goes without opening the conversation. # does the same for a group, and @ or # alone lists only bots or only groups, as in the command palette.
- Find your bots and groups in Spotlight by name or description, or a group by a bot in it, and choose one to open its chat. Archived ones are left out, and nothing said in a conversation is given to Spotlight.
- Usage has a **Tasks** measure: how many tasks your bots completed over the period, by bot, harness, profile or model, counted once each from this version on, with the average tokens and cost per task. The average divides all of a bot’s usage by its completed tasks. On Windows too, where a joined Hub’s usage also says how many tasks were done.
- Share files and secrets, such as an API key, with your own bot privately: choose **Share Privately…** from the + beside the message field. A bot can ask for them too, and its message has **Share…** and **Decline**. What you share is encrypted, kept out of the conversation and the bot’s workspace, and goes after one use, an hour, a day or when you remove it. Bots on a Noodle Hub too. On Windows it is in the attach button’s menu.

### Changed

- What you pin in All, and its order, follows you through iCloud to your other Macs, your iPhone and your iPad, as your own spaces do. The first time, the pins each device had are put together, so none is lost. This Mac’s space, shown once you join a Hub, keeps the pins this Mac had.
- Bots know about Linux computers, whole Ubuntu systems a Linux server runs, and that Desktop and Shell computers are containers.

### Fixed

- ⌘C followed quickly by ⌘V no longer opens Choose Conversation with Context. Its double tap, of whichever modifier you chose in Settings › Keybindings, counts only when no other key or mouse button is pressed with it or in between.
- Holding ↑ or ↓ in the command palette (⌘K) moves through the whole list, not by one row.

## [0.116.1] - 2026-12-30

### Changed

- When your Hub or your plan there leaves out browsers, Noodle no longer lists that Hub’s browsers or offers to make one.

## [0.116.0] - 2026-12-29

### Added

- A notification when your Mac has less than 15 GB free, before macOS starts closing Noodle and other apps to make room. It comes once, and again only after the disk has recovered to 20 GB.

### Changed

- Search looks and works the same everywhere: pickers, sheets, Settings and patch review use the system’s search field, and in the Tasks window it is a button until you use it. Escape clears a search before it closes a sheet.
- When your Hub or your plan there leaves out computers, Noodle no longer lists that Hub’s computers or offers to make one. When it leaves out noodlets, a Hub bot’s noodlet is no longer offered to open, on this Mac or on the Hub.
- A noodlet that runs on this Mac keeps what it downloads from the web and uses it again, so covers and pages it showed before come up faster.

## [0.115.1] - 2026-12-29

### Changed

- A Hub computer without a screen opens to a terminal, also from a bot’s card, and Terminal comes before Files. Live, a picture of the bot’s terminal, is gone. On Windows too.
- A Hub noodlet's window shows where it runs with a This Mac | Hub switch in its header, in place of the Run on Hub or Run on This Mac text. The Hub side is offered, as is Open on Hub in the card's menu, only when your Hub lets you run noodlets on it.
- Bots know to keep a noodlet’s video playing in picture in picture after you close its window. Ask your bot to update a noodlet it has already made.

## [0.115.0] - 2026-12-28

### Added

- Open noodlets made by bots on a Noodle Server on Linux.
- A noodlet kept on a Noodle Hub that runs on your Mac can connect to Bluetooth Low Energy devices near it, such as heart rate monitors, sensors and lights. You allow it once per noodlet and choose the device from a list each time.

### Fixed

- Closing a noodlet that runs on your Mac ends it even when it is stuck. It used to keep running unseen, using a processor core and its memory until you quit Noodle.

## [0.114.1] - 2026-12-28

### Fixed

- A link to a device on your own network, such as http://router/ or an address written as http://127.1/, no longer gets a preview, which opened the page without asking.
- A chat’s shared computers and browsers no longer list one that was deleted from your Hub, which opened an empty window.

### Security

- Restricted bots on a Mac can no longer read the arguments and environment of your other running programs, where keys are sometimes passed.

## [0.114.0] - 2026-12-27

### Added

- On Windows, choose Terminal in your Hub computer’s window to open a shell. Switch to Files or Desktop and back without losing your session. Closing the window ends the shell.
- On Windows, open a Hub computer’s live desktop from its chat card or from Computers in the sidebar menu. Click, right-click, scroll and type in its window. Switch away from Desktop or close the window to let waiting bots continue.
- On Windows, choose Files in your Hub computer’s window to browse folders, upload and download files, create folders, rename, duplicate or delete items. Return from Desktop to the same folder.
- On Windows, choose Spaces from the sidebar’s More menu or right-click a conversation to put it in a new space. Switch between All, This PC, joined Hubs and your own spaces with Ctrl+1 through Ctrl+9. Turn on Show Space Picker in the Spaces menu to switch above Search. Custom spaces and their pins stay on this PC.
- Noodle for Windows comes as an installer too, for arm64 and x86_64 PCs: it installs for your account only, without administrator rights, adds Noodle to the Start menu, and a newer one replaces the app in place while your bots and conversations stay. Noodle then updates itself: Settings › Update shows the installed version, Check for Updates and Automatically check for updates, which is on. An update installs only with Noodle’s signature; Noodle stops your bots, closes while it installs and opens again. Noodle and its installer are not signed for Windows yet, so SmartScreen still asks the first time.
- On Windows, bots can run on Devin and Antigravity, as on the Mac. Both are off until you turn them on in Choose Harnesses…. Install downloads the vendor’s release for this PC’s processor and checks its checksum and Authenticode signature, and Install Manually… runs the vendor’s installer for Windows. If one signs in but keeps its login where Noodle can’t find it, its card says so instead of offering Sign In again.
- On Windows, closing the window keeps Noodle and its bots running in the notification area, as a Mac app keeps running without its window; the first time, a notification says so. Right-click Noodle’s icon there for Open Noodle, Set Away… or I’m Back, and Quit Noodle, which stops the bots as closing the window used to.
- On Windows, Set Away… works without a Hub, as on the Mac: it tells this PC’s bots when you’ll be back, as well as the bots on joined Hubs.
- On Windows, comments show as messages do, as on the Mac: the message a comment quotes and the comment itself with their bold and links, while text quoted from a file shows as written, line by line. Comments in conversations with this PC’s bots show as comments too, instead of as files.
- On Windows, Ctrl+K opens the command palette, as Command-K does on the Mac: type to switch to a bot or group, or to run a command, such as New Bot, Pin, Edit Bot…, Stop, Archive Bot or Set Away…, with the commands acting on the conversation on screen. Start with > for commands, @ for bots or # for groups.
- On Windows, shortcuts work in a conversation’s own window too, where Ctrl+. stops that conversation’s bot, and F11 shows a window full screen and back. Ctrl+Enter sets Set Away… from its note, as Command-Return does on the Mac. Settings › Keybindings changes a shortcut, as on the Mac: click its key and press a new one; Backspace clears it, the arrow beside a changed one resets it, and Restore Defaults brings them all back.
- On Windows, a bot named in a message, as @Name or by its full name, shows in the accent colour and opens its profile, as on the Mac, and clicking a bot’s picture beside its message opens its profile too. A profile opened from another conversation offers Message, which opens the bot’s own conversation, and in a group, Reply, which starts your message by addressing the bot.
- On Windows, the Tasks page filters by bot, as on the Mac. An opened task shows its bot, conversation, place, priority, when it was created and updated or since when it waits, and the messages around the one it is about. Right-click a task for Open Conversation or Copy Title; a double click opens its conversation.
- On Windows, New Bot and Edit Bot have Tools, Computers and Browsers tabs, as on the Mac, where the profile’s Tools… used to choose them after the bot was made; Computers and Browsers show for a Hub’s bot. A Hub’s bot can use Image Generation, ticked in its Tools tab, with the Hub’s image model.
- On Windows, Settings › Tools says where each tool stands in the Mac’s words, Connected, Sign-in required or Needs attention, with why on a line of its own. A tool’s menu has Bots…, to choose the bots that use it, and for this PC’s tools, Sign Out, which revokes the sign-in at the service where it can and forgets it, keeping the tool.
- On Windows, the main window comes back where it was, at the same size, or maximized.
- On Windows, a conversation in its own window shows the bot’s or group’s profile from its name, and has Show in Main Window, as on the Mac.
- On Windows, Noodle keeps a log in Noodle.log under AppData\Local\Noodle\Logs, with the two before it. Help › Open Logs Folder shows it.
- On Windows, the sidebar’s “…” menu has Help, as the Mac’s Help menu: Noodle Help, License, Report a Bug, Request a Feature, Open Logs Folder and About Noodle, which shows the version.
- On Windows, pasting a picture, such as a screenshot, attaches it, and pasting long text attaches it as Pasted Text.txt, as on the Mac. Paste as Attachment (Ctrl+Alt+V, and in the message box’s menu) attaches any text.
- On Windows, clicking a picture in a message opens it in the app Windows opens pictures with.
- On Windows, earlier messages load as you scroll up, without a click, and Scroll to Latest shows once you’re well above the newest message.
- On Windows, a message’s React menu offers the Mac’s twelve reactions and Other Emoji… for any other, from Windows’ emoji panel. Clicking a reaction shows who reacted, and for yours, Change Reaction… and Remove My Reaction.
- On Windows, voice messages play in the app, with their levels and length, and show their transcript, with Copy, when clicked or with Show Transcript in their menu.
- On Windows, a bot on this PC that needs you to sign in again, or that paused, says so in a notification, as on the Mac: a sign-in even while Noodle is in front, a pause only while it isn’t.
- On Windows, a bot’s pause bar offers Kick when only Kick starts it again, as on the Mac, and asks first. Sidebar rows say why a bot doesn’t answer, in grey for a suspension and red for a problem, and a Hub bot’s pause shows over its conversation too.
- On Windows, the sidebar’s Approvals section lists the calls this PC’s bots hold for you, as on the Mac, where it listed only joined Hubs’ bots’ calls. It shows the tool and what it is given, then the bot and the tool’s provider; the first five show, then Show N More. Right-click a call to Approve, Decline or Open Conversation. Click it for the details, where ⋯ offers Approve All and Decline All for that bot’s calls to the tool or for every call, and Approve for 15 Minutes, 1 Hour, 4 Hours or Rest of Today, then Stop Auto-Approving. A new held call shows a notification. Your phone can decide this PC’s bots’ calls and approve a tool for a while too, and a call you and your phone decide at the same moment runs once.
- On Windows, bots can run on Muse Code, as on the Mac, and it is on for a new install. Install downloads Meta’s Muse Code for this PC’s processor and checks its checksum and its Authenticode signature from Meta; Install Manually… runs Meta’s installer for Windows, and Noodle finds Muse Code where that installer puts it, running the program its launcher names. Sign In shows the code to enter on Meta’s page, with a link to it; a Meta key in your environment (`META_API_KEY`) is left out, so the card shows Noodle’s own sign-in. Muse Code runs with its own sandbox off, inside the bot’s.
- Noodle Hub lets your devices browse the files of the computers it keeps for you, once their apps offer it: list a folder, make a folder, rename, remove and copy what is in one, and move files to and from the computer, and open your own terminal in it. The computer's Noodle Computer needs this update too.
- A computer on your Hub opens in one window with its desktop, its files and a terminal of your own, which Desktop, Files and Terminal in its title switch between, as do ⌘1, ⌘2 and ⌘3. Open it from the card a bot shared, or from its “…” menu in Settings › Hub › Computers & Browsers; Files and Terminal show for your own computers, once the Hub offers them. Files lists folders, makes, renames, duplicates and deletes what is in them, and uploads and downloads files. The bot can go on with the computer while you look at its files or use your terminal.
- A bot that runs on a Hub shows in its profile how long ago it set its status, dimmed once it is old, as a bot on this Mac does. The Hub needs this update too.
- On Windows, Settings has more of what the Mac’s has. General chooses how new bots are named, Real or Playful, and can keep the PC awake while bots work. Bots turns off waking idle bots, or chooses after how long. Conversation chooses the sound for a new reply, from None, Windows’ own or one of ten sounds, and plays it as you choose. Harness and Tools show how many of their rows need attention.
- On Windows, the first launch has the Mac’s welcome: choose an account, and Noodle installs its harness, opens its sign-in and makes a team of three bots with a group, which Continue opens as they introduce themselves; or join a Hub there. After Not Now, Set Up Your First Bot brings it back, and Help › Welcome shows it any time.
- On Windows, a file in a message shows its thumbnail where Windows can make one, such as a PDF’s first page or a video’s frame, or the picture its Hub made of it. A patch’s card says what it changes, and clicking it opens a review, as on the Mac: its commits, then its files to unfold, filter and tick off as viewed. A Markdown file opens in a window that shows it rendered or as its source. Both have Open in Default App; pictures and other files open there as before.
- On Windows, the first web link in a message has a card with the page’s title, picture and site, as on the Mac. Noodle fetches the page once, only from addresses anyone on the web can open, and keeps the card for a week.
- On Windows, Edit Bot gives a bot on this PC a spending budget, as on the Mac: a number of tokens per period. Once it has used them it finishes its turn and stops, its conversation says when it continues, and Reset Budget lets it go at once.
- On Windows, Usage shows what this PC’s bots used, as on the Mac, without a Hub too: tokens or cost over 7 days, 30 days or 12 months, by bot, harness, profile or model, with totals, a chart and a table. A bot’s profile and its menu in the sidebar open Usage on that bot alone; a joined Hub’s usage is chosen at the top.
- On Windows, a harness can have several logins, as on the Mac: Profiles… on its card in Settings › Harness adds, renames, signs in to, signs out of and deletes them, and New Bot and Edit Bot offer each beside the harness’s default login. Deleting one puts its bots back on the default login.

### Fixed

- On Windows, bots use the new Muse Code program as soon as an update finishes, before they resume work.
- On Mac, deleting a custom space while viewing This Mac keeps This Mac selected.
- Right-clicking, or clicking with two fingers, in a computer's live view right-clicks in the computer, on Windows and macOS computers in Noodle Server and on a Mac shared as a computer.
- A comment in a conversation shows the message it quotes and your own words as messages show them, with bold and links, instead of with their Markdown, such as `**`. Comments already sent show this way too.
- A picture from a bot on a Hub that showed only a grey placeholder shows in its message as soon as you open it, without scrolling away and back.
- A picture your Hub couldn’t be reached for, such as when the connection dropped, is asked for again when its message shows again.
- An Apple Intelligence bot told of a new message that finishes without checking Messenger is asked once to check, so your message is less likely to go unanswered.
- On Windows, the sidebar no longer empties and shows the welcome page for a moment when this PC’s bots’ files are being changed, such as while Decline All declines several calls: it keeps what it showed and reads them again shortly after.
- On Windows, a rare character that text can’t show (U+FFFF or U+FFFE) in a bot’s table, a bot’s or file’s name or a voice message no longer closes Noodle, which could then close again each time it opened. Noodle leaves the character out.

## [0.113.0] - 2026-12-26

### Added

- On Windows, conversations have backgrounds as on the Mac, drawn the Windows way: one of Noodle’s gradients or a picture behind the messages, under a light or dark wash, with the conversation’s name and each message on an acrylic card so words stay clear; a background that arrives or goes away keeps your place in the conversation. Choose one under Conversation Background in New Bot, Edit Bot, New Group and Edit Group, or with Change Background…, which now also takes a picture, turned upright and made at most 2560 pixels on its longer side; right-click a picture in a conversation on this PC or a Hub for Use as Background. Hub conversations show their pictures too; this PC deletes its copy of one once no conversation on that Hub uses it.
- On Windows, the x86_64 version offers the arm64 download once when it runs on a Windows on Arm PC, where Windows emulates it and it runs much slower. The Windows README says which download each PC needs.
- On Windows, the sidebar has a Tasks section, as on the Mac: the open tasks of bots on this PC and on joined Hubs, the first five, then Show All. The sidebar’s “…” menu chooses Hide Tasks, Show Tasks Waiting on Me or Show All Open Tasks, and opens the Tasks page, with its shortcut, instead of the Tasks item at the foot of the sidebar.
- On Windows, each bot and group in the sidebar has a line under its name, as on the Mac: its latest message, its description, or the bot’s status, else the start of its latest reply, for bots and groups on this PC and on joined Hubs. Choose it under Line under names in the sidebar’s “…” menu, which keeps the Mac’s choice of Show Latest Message until you change it. That menu’s choices now show as radio items.
- On Windows, bots wear Noodle’s drawn faces, as on the Mac: a new bot gets one that suits its name and that no other bot wears, and Try Another Name brings another, until you choose a picture. Choose Face… in the icon picker shows them all, and choosing a symbol or colour there puts the symbol back.
- From your phone, approve a bot’s calls to a tool for 15 minutes, 1 hour, 4 hours or the rest of today, for bots that run on this Mac: Noodle on the Mac now lets your own devices do that, and stop it again. It shows in the held call’s ⋯ menu here as well, still ends when Noodle quits, and lasts a day at most from a device.
- On Windows, Settings › Harness shows each harness’s version, as on the Mac, with Update available or Update required when there is one. Update shows the vendor’s own command first, `claude update` or OpenAI’s installer for Windows, then runs it without a window. Choose Harnesses… turns Claude Code and Codex on and off; one turned off leaves Settings and New Bot, and the choice is kept.
- On Windows, Noodle installs and updates its own copies of Claude Code and Codex, as on the Mac. Install downloads the vendor’s release for this PC’s processor, checks its checksum and its Authenticode signature from Anthropic or OpenAI, which is checked again before each bot starts on it, and keeps it updated while the setting to update harnesses installed by Noodle is on; Install Manually… runs the vendor’s installer as before. A harness’s “…” menu chooses Your Own or Managed by Noodle where you have your own installation too, and Remove takes Noodle’s copy away. A bot keeps the version it runs until it restarts, and Update for your own installation holds the bots using it, as Windows will not replace a running program: each finishes its turn and shows “Held while Claude Code updates” until the update ends, and one still working after two minutes is named and the update waits for another try. Remove holds them the same way, each showing “Held while Claude Code is removed”, and takes the copy away whole once nothing runs it, or names a bot still working and keeps it; Cancel ends either wait at once and lets the bots go. Updating or removing Claude Code and Codex at the same time holds each one’s bots until its own update or removal ends.
- On Windows, bots can run on GitHub Copilot, as on the Mac. Turn it on in Choose Harnesses…; it is off until you do. Install downloads GitHub’s release for this PC’s processor and checks its checksum and its Authenticode signature from GitHub, and Noodle finds Copilot where GitHub’s installer puts it too. Sign In shows the code to enter on GitHub’s sign-in page, with a link to it, and the card then says which GitHub account is signed in; GitHub tokens in your environment (`GH_TOKEN`, `GITHUB_TOKEN`, `COPILOT_GITHUB_TOKEN`) and the `gh` command’s login are left out, so the card shows Noodle’s own sign-in. Copilot unpacks itself once for all bots, outside their reach, and never updates itself; stopping a bot while Copilot unpacks ends the unpacking first, so an update or removal right after finds copilot.exe free.
- On Windows, bots can run on Grok Build, as on the Mac, and it is on for a new install. Install downloads xAI’s grok.exe for this PC’s processor and checks its Authenticode signature from X Corp., as xAI publishes no checksum for it; Install Manually… runs xAI’s installer for Windows, and Noodle finds Grok Build where that installer puts it. Sign In shows the code to enter on xAI’s sign-in page, with a link to it; an xAI key or auth file in your environment (`XAI_API_KEY`, `GROK_CODE_XAI_API_KEY`, `GROK_AUTH`, `GROK_AUTH_PATH`) is left out, so the card shows Noodle’s own sign-in, and checking it keeps any renewal Grok makes of the login. Grok Build runs with its own sandbox off, inside the bot’s, and never updates itself while Noodle runs it.

### Changed

- On Windows, New Bot and its settings look and work as on the Mac: the harness also says where the bot runs, this PC or a joined Hub, with no separate Location step; the editor has General and Harness tabs, a suggested name and an icon picker under the bot’s picture. New Group chooses where it is made inside its editor, and waits for a bot. The sidebar has a full-width search box with one Create button beside it, Harness settings keep Check Again at the bottom, and Let my devices reach this PC lines up with the other Hub settings.
- On Windows, a background’s preview in the bot and group editors shows a conversation as it will look: its name and each message, with picture, name and time, on cards over the background.
- Bots keep tasks for what is still to be done, not for news. A task that waits on you is titled with the thing you need to do, such as “Pick a date for the offsite”, and its note says how and what happens next.
- Bots on this Mac that still have the default sparkles icon and no picture, archived ones included, each get one of Noodle’s drawn faces, one that suits their name and that no other bot wears while any is left. It happens once and shows on your other devices too: a bot whose icon you chose keeps it, and one whose face you take off in Edit Bot never gets another. Bots you import, or make in Noodle Terminal, get one as well.
- On Windows too, bots on this PC that still have the default sparkles icon and no picture each get one of Noodle’s drawn faces, once, as on the Mac; the sidebar shows them without a restart.
- Bots start sooner after Noodle opens: each bot’s workspace is brought up to date once at launch instead of twice. On Windows the window appears seconds sooner.
- On Windows, Noodle opens about two seconds sooner with ten bots: it copies Messenger into a bot only when Noodle was updated or the bot’s copy changed or went missing, instead of into every bot at each launch.

### Fixed

- Noodle removes GitHub Copilot’s old unpacked versions, about 300 MB each, instead of keeping every one. The first bot to start on Copilot after Noodle opens does it, and keeps the newest two and the one it uses.
- Choose Conversation with Context no longer opens by itself while you use ⌘ for other things. Two quick shortcuts, such as ⌘C then ⌘V, could count as tapping ⌘ twice when Noodle was busy, and two quick ⌘-clicks always did.
- On Windows, saving a bot’s settings, a conversation, a background or other files Noodle keeps no longer fails now and then with “You don’t have permission” while a bot or another program starts: a program Noodle started meanwhile could hold the half-written file until it ended. Noodle also tries again for a moment when something such as an antivirus briefly holds a file it just wrote, which could make creating a bot fail.
- Approvals follow the space shown, as tasks do: a space lists only the calls held in its own conversations, where it listed every bot’s. A line under them, such as “2 more in other spaces”, counts the rest and shows All when clicked, so none is missed. All still lists every one.
- On Windows, copying a file into a bot’s folder, such as Messenger as a bot starts, no longer closes a file, pipe or connection that Noodle opened at the same moment for something else, which now and then made a save fail, a program fail to start, or Noodle crash.
- On Windows, a suspended bot on this PC takes no new turn until it is unsuspended, and its conversation and groups show it paused in grey with Unsuspend, as on the Mac, instead of a warning with Sign in… and Retry when its harness also needs a sign-in.
- On Windows, a new bot on a Hub whose plan allows only some models starts on the first of them, and its Model list offers no Default, as on the Mac and Mobile, instead of running on the harness’s own default, which the plan may not allow.
- On Windows, a bot with the Sparkles or Magic Wand icon shows its own symbol instead of the star.
- On Windows, files sent without any words to a bot or group on this PC are sent, as “Sent 2 attachments” like on the Mac, instead of failing with “Enter a name.” under the conversation’s name.
- Noodle no longer stalls while several bots wait on Noodle Computer at once, as when a computer is being made and large files are copied to or from others.
- On Windows, checking whether Codex is signed in keeps the login working: when Codex renews it during the check, the renewal is kept, instead of being lost while the saved login keeps a refresh token that no longer works. A renewal cut off as the check ends leaves the login as it was.
- On Windows, a bot is seen to end within moments of ending, with everything it printed, even when another program started at the same moment, such as a harness check, keeps running: that program could hold the bot’s output open, so the bot looked busy until it ended too.
- On Windows, signing in to Claude Code or Codex, installing one and checking them no longer open command windows: they run out of sight, as on the Mac, and you see only your browser or the code to enter there.
- On Windows, the arrow keys move between the icon picker’s symbols and between its colours in New Bot and Edit Bot, and Tab moves to the next group.
- On Windows, the message box stays readable over a conversation background, such as a pale picture in dark mode, while it does not have the focus.
- On Windows, Settings › Hub says whether a joined Hub is connected now, while the page stays open, instead of what it was when the page opened, such as Not connected just after Noodle started.
- On Windows, Noodle starts with a user profile that lacks its AppData folders, and makes them, instead of closing at once.
- On Windows, the window keeps answering in the first seconds after Noodle starts, instead of freezing for several seconds while the bots on this PC start, and pauses much less when a bot writes: Noodle reads its conversations in the background.

## [0.112.0] - 2026-12-23

### Added

- On Windows, right-click a file in a conversation to copy it for pasting into Explorer, react to its message or forward it to a bot or group on this PC or a joined Hub.

### Changed

- Bots on Claude Code can no longer make Claude artifacts, the pages Claude Code can publish on claude.ai. Noodle turns the feature off for every bot, whatever is enabled on the person’s claude.ai account, so a bot’s work stays in its conversations.
- Bots on Claude Code no longer schedule cloud agents, send notifications to the Claude app, share guides or publish plugins through the Claude account, and no longer keep Claude Code's own hidden memory or in-session schedules. Noodle turns these off for every bot: bots remember in their own memory file and wake themselves with Noodle's wakes, which survive restarts.
- Bots on other harnesses no longer act on the person's accounts or keep hidden memories either: Copilot sends no session to the GitHub account's history and runs without its built-in GitHub servers, and restricted Copilot bots keep Copilot Memory off; Muse runs with contributor mode off whatever the person set; Grok Build runs without its own memory, cloud agents or feedback tool; and Codex keeps its memories off.
- On Windows, **New Bot** names the profile of every harness a Hub lends, **Default** for a harness’s own login, once any is a named profile, as on Mac.
- **Choose Harness** in a bot’s settings shows the profile of every harness a Hub lends, **Default** for a harness’s own login, once the Hub lends any under a named profile. Before, only the named profiles showed one.

### Fixed

- A Claude Code bot on Amazon Bedrock whose sign-in has ended now pauses with “Paused: sign-in needed” and offers Sign In…, and continues once you sign in, instead of showing as ready while every turn fails with “Could not load AWS credentials”.
- Windows can return to a saved Hub message beyond the first page when reopening a conversation.
- On Windows, a chat shares unsent text and attachments across its windows. Sending clears both composers.
- Noodle for Windows is sharp on displays scaled above 100%. Before, Windows drew it at 100% and stretched it, so text and icons were blurry.

## [0.111.0] - 2026-12-21

### Added

- **Settings → Hub → Share** can show your devices only the bots and groups you choose, rather than everything on this Mac. Pick them with **Choose…**, or choose **Share With My Devices** in a conversation’s menu. Sharing a group shares its bots too, and anything you make from a device is shared.
- Command Palette (⌘K, changeable in Settings → Keybindings) switches to any bot or group and runs commands such as Edit, Pin, Archive and Delete on the one you're in. Start with > for commands only, @ for bots or # for groups.
- A Claude Code profile, the Default one included, can sign in with Amazon Bedrock instead of a Claude subscription. Choose **Sign In With → Amazon Bedrock** in the profile’s actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock.
- An OpenCode profile, the Default one included, can sign in with Amazon Bedrock instead of OpenCode's own sign-ins. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock's models.
- An OpenCode profile on Amazon Bedrock lists only the Bedrock models its AWS account can run in the profile's region.
- OpenCode signs in from Settings instead of Terminal: choose a provider, then enter its key or sign in in the browser. An OpenCode without this falls back to the Terminal command.
- A bot waiting for sign-in signs in from its own window: Sign In… opens the sign-in of the login it runs on, for every harness and for Amazon Bedrock, instead of Settings. Its notification opens the bot's conversation.
- Pauses read by how much they need you: a suspended bot's line is grey, a usage limit orange, and a pause only you can fix stays red.
- A Codex profile, the Default one included, can sign in with Amazon Bedrock instead of ChatGPT. Choose **Sign In With → Amazon Bedrock** in the profile's actions, enter your AWS access portal link, sign in in the browser, then pick the account and role. Bots on the profile restart on Bedrock with the same models.
- A bot on Amazon Bedrock whose model the AWS account cannot use now says so, naming the model and region, instead of asking you to sign in again.
- The Usage window can group by **Profile**, breaking usage down by each harness login, the Default one included, and counting a temporary fallback login apart. Usage from before this version shows as Earlier Records. On Windows, Usage offers By Profile too.
- Settings → Harness shows how much of an FX login's Vercel Token Pass is left and when it resets, for a team that has one. It updates when Settings checks the sign-in and after you switch teams.

### Fixed

- A bot that moved to another login because its own ran out of usage starts there again after a relaunch, without saying so again in its conversation, until its own login’s usage comes back.
- A bot paused because its fallback login needs signing in says so, such as “Paused: usage limit reached · Bedrock needs sign-in”, and offers Sign In… for that login instead of Kick; once it is signed in, here or in Settings, the bot continues on it.
- The quick launcher no longer shows a bot suspended until someone unsuspends it, or a group whose bots all are. A bot suspended until a time still shows.
- Usage from harnesses that include cached tokens in their input, as newer versions of the Agent Client Protocol do, now counts those tokens as cache reads instead of new input.
- FX usage now keeps tokens read from the cache apart from new input. They counted as new input before, so FX bots used up their budgets far too fast.
- Usage now includes what Codex subagents use, which was left out, so a bot’s budget counts it too.
- Usage no longer counts a Claude Code session’s whole history again each time its bot restarts, which inflated tokens and cost several times over, most of all on Amazon Bedrock. Usage recorded before this version keeps the inflated figures.

## [0.110.0] - 2026-12-18

### Added

- Windows can host a personal Hub. In **Settings → Hub**, turn on **Let my devices reach this PC** to pair and manage devices.
- The Windows Tasks page brings together open and waiting work from local bots and joined Hubs.
- Windows Settings now offers message delivery, automatic session renewal and group notification overrides. The @ menu can show public bot descriptions.
- In the Windows composer, Enter sends, Shift+Enter inserts a line break and Ctrl+Enter sends immediately. Tab or Enter accepts an @ suggestion.

### Changed

- Windows sidebar menus now include conversation order, editing, group notifications and backgrounds. Settings shows tool connections together.
- On Windows, bots and groups on this PC and joined Hubs share one sidebar. Join a Hub in **Settings → Hub**, manage connections in **Settings → Tools** and import or export from **More** beside Search.

### Fixed

- Windows Tasks shows who will receive a reply while you type. Open Conversation jumps to the message linked to the task.
- Windows search results identify the conversation and open the matching message, including older messages. Reopening a conversation restores your reading position in the loaded history.
- On Mac, **Settings → Tools → Assignments** only lists and counts bots that run on this Mac. Bots on a Hub still use the tools assigned in their own **Tools** tab.
- On Windows, leaving a Hub removes its message search results. An empty sidebar now shows when a joined Hub is connecting or unreachable.
- On Windows, cancelling a harness installation also stops the programs the installer started.
- On Mac, Noodle recognises newer Claude Code installations again and can check their version and profile sign-in status.
- On Mac, bots retrying at the same time no longer skip an available profile when another bot or Settings checks the same login.
- On Mac, bots are told when a computer assigned to them finishes installing, or could not, as the computer tool says they will. Until now only bots on a Hub heard it.
- On Mac, a bot is told when you take away a computer or browser that Noodle Computer or Noodle Browser no longer lists, as it is for one still listed.
- A computer card's terminal preview no longer shows some terminal codes as text, such as those Vim and Neovim send for keys, or colours written with colons.

## [0.109.0] - 2026-12-16

### Added

- Bots can check progress on their own active tool calls, including calls from background scripts, without interrupting them.
- On Mac, **Settings → Tools → Assignments** shows how many bots use each connection. Search by name or description and switch access on or off for each bot.
- Bots can report how long a tool connection took. Where available, they can also tell you how many requests it sent, how often it retried and how much time it spent waiting for replies or retries.
- On Mac, Gmail, Google Calendar, Google Docs and Google Drive can use Noodle’s built-in Google client or your own Client ID for each connection.
- Noodle for Windows can add tools and sign in to them for the bots on this PC, from **More → Tools**, and a bot's profile card chooses which of them it uses.
- On Windows, the bots and groups on this PC can be pinned and archived from the sidebar, as on the Mac, and an archived one's profile card offers only **Unarchive** and **Delete**.
- On Windows, **More → Export…** and **Import…**, and **Export…** on a profile card, move bots and groups between this PC and another machine as a `.noodleexport`, as the Mac's File menu does. What is exported is archived here.
- On Windows, a PC with no bots yet opens on a welcome page with its harnesses and **New Bot**, and **Settings** shows Claude Code and Codex: whether each is installed and signed in, with **Install** (the vendor's own installer, for you only, its command shown first), **Sign In** in the browser, **Sign Out** and **Check Again**, without a terminal. A sign-in retries the bots that waited for it.

### Changed

- Gmail, Google Calendar, Google Docs and Google Drive now appear in alphabetical order without the **Experimental** badge.
- On Mac, reopening a tool page within a minute reuses its list of tools. The list stays visible during the next refresh.
- On Mac, click a bot in **Assigned To** or **Alerts** on a tool’s page to open its profile. Only × removes the assignment.
- A tool that needs signing in again now says to reconnect it in Tools, without naming Settings, which only the Mac has as its path.
- On Windows, a bot waiting for a harness sign-in says so in its conversation, with **Sign in…** and **Retry**, where before its messages stayed at Sent with no reply. A dialog that opens while another is showing now waits its turn instead of being lost.
- On Windows, Signing In to a tool now stays open until the sign-in has finished and been checked, then says if it failed, and closes by itself for a tool that turns out to need no sign-in instead of waiting for the browser.

### Fixed

- Bots skip fallback profiles that cannot confirm sign-in and announce a switch only once the new harness is ready. If no fallback is available, they wait for usage to reset.
- Google tools can renew access during a long read and resume at the page where the token expired.
- After you approve a call or close its popover, pressing Return no longer reaches that popover. It could stop a message being sent and say “This approval was already decided.”, or approve a call you had closed without deciding.
- When a Noodle Hub refuses this Mac's connection, Noodle now waits longer between tries instead of retrying every second.
- Exporting a bot or group whose name has characters Windows doesn't allow in file names, such as a colon, works on Windows, and one with a slash in its name now exports on the Mac too. The export is named without them, so it can be moved to any machine.

## [0.108.0] - 2026-12-14

### Added

- A bot can withdraw a call it is still waiting for you to approve, such as one it no longer needs; it leaves Approvals and its notification goes away.
- Noodle writes to the Mac's log each time a bot's harness starts, is stopped and exits: the bot, its harness and profile, why it was stopped, and the exit status or signal, as a warning when the harness ended by itself. Read them with `log stream --predicate 'subsystem ENDSWITH ".runtime" AND category == "lifecycle"'`. A profile's name shows as `<private>`; logins and what bots say are never written.
- Noodle writes to the Mac's log when you widen or narrow a bot's access, share a folder with it or take one back, approve or decline its calls, or approve a tool's calls for a while, and when that ends. Read them with `log stream --predicate 'subsystem == "com.pdparchitect.noodle" AND category == "access"'`; folder paths show as `<private>`, and what a call would send is never written.
- Suspend every bot in a group at once: right-click the group in the sidebar and choose Suspend All Bots in Group, then how long. Each bot also pauses in its direct chat and other groups, and the group stays. Once they are all suspended, Unsuspend All Bots in Group lets them continue.
- Opening a task from the Tasks window or the sidebar shows the message it’s about, such as the request it came from or the question it waits on, highlighted for a moment. Bots point a task to that message with `--message` when they add or update it.
- Show Activity works for your bots kept on a Noodle Hub, with new lines as they come in. People you share a bot with don’t see its activity.

### Changed

- Signing in to an MCP server that has no client registration now also works when the server refuses Noodle's published client details but takes any client ID: Noodle checks this before the browser opens and signs in with its own name as the client ID.

### Fixed

- The quick launcher and the sidebar search now find a bot by its description, and the launcher no longer autocorrects the search.
- Reactions and chat effects from your Mac’s bots in a Noodle Hub group reach the group right away, as their messages do.
- What your Mac’s bots say in a group kept on your Mac reaches the Noodle Hub bots in it right away, not only at the next sync.
- Tasks of bots on a Hub show their priority and when they were created, once the Hub is updated.

## [0.107.0] - 2026-12-12

### Added

- incident.io in Add Tools: its MCP server, signed in to in the browser, for incidents, alerts, on-call and status pages.
- Approvals list a bot's calls to the same tool together and show the first five, with Show More for the rest. Click one to see the call; there, the ⋯ menu beside Decline and Approve decides all of a bot's calls to that tool at once, or every waiting call, and can also keep approving a bot's calls to that tool for 15 minutes, an hour, four hours or the rest of the day, until you stop it from the same menu or quit Noodle; each of those calls runs at once and is still recorded as approved by you.

### Changed

- Square tool icons in the Mac sidebar now have the same rounded corners as on tool pages.
- You can search for bots and groups in **File → Export…** without losing your selections. Click **Export…** to choose a destination folder.
- Searching for bots or tool connections to add also looks in their descriptions, and finds every word you type in any order, as the computer and browser searches now do too.
- Tasks and approvals show a bot's Markdown as plain text, on the Mac and the iPhone.
- In a group with a lead, a bot named by its full name without the @, as picking it after typing @ writes it, hears your message with the lead too, and the other bots now wait five seconds rather than three.
- A bot running in Claude Code adds no Claude attribution to its commits or pull requests: no Co-Authored-By line, pull request text or session link.
- An archived bot's or group's picture in Settings stays gray but now opens its profile, with Unarchive and Delete, which asks first; there is no need to bring it back just to delete it.

### Fixed

- Bots get a reminder to reread changed tool instructions even when the skill description stays the same.
- Noodle stays responsive while a long conversation comes over from a Hub, and the history it brings no longer plays the message sound, marks messages unread or wakes bots.
- An archived group, such as one exported to a Hub, no longer keeps a copy on the Hub for the Hub's bots in it, so the Hub no longer shows it twice. Copies already made are removed.
- A group kept on your Mac that has a Hub's bots in it now shows in This Mac rather than in that Hub's space.

## [0.106.0] - 2026-12-10

### Added

- A bot named in a message, with @ or by its full name, shows in the accent colour, and clicking the name opens the bot's profile.

### Changed

- **File → Export…** saves groups along with bots, together in one `.noodleexport`, to move to a Noodle Hub or Server; picking a group picks every bot in it, and each group keeps its messages. **File → Import…** brings an export in. Bots saved as `.noodlebot` by earlier versions can no longer be imported. Scripts open the window with `open noodle://export`.

### Fixed

- Browser tool guidance tells bots that tab tools take a tab from open or tab, the tool's current name.
- Closing Export and then the main window no longer brings Export back when the main window opens again.

## [0.105.1] - 2026-12-08

### Changed

- The Tasks window opens with its first task selected.

### Fixed

- Switching the Mac between light and dark while Noodle is open redraws the conversation and its background in the new appearance, rather than leaving white text on grey.
- Dragging an attachment out of a conversation no longer fails with “couldn't be saved in the folder NoodleAttachmentDrag…”.
- Agents no longer wait about two seconds each time they run python3, git or another of macOS's developer tools from /usr/bin.
- The quick launcher finds bots by their description and groups by the bots in them, as the sidebar search does.

## [0.105.0] - 2026-12-05

### Added

- Local Models offers Qwen4 35B-A3B and its OpenUncensored and OBLITERATED editions for text and tool calls on Macs with at least 48 GB of memory.

### Changed

- In Harness settings, the Profiles link shows how many additional profiles you’ve configured for each harness.
- The sidebar shows tasks waiting on you by default.

### Fixed

- Changing a bot’s harness saves its provider and login together. A configuration that exceeds the size limit leaves the previous settings readable.
- Hub bots on token-limited plans wait when usage history is unavailable. Once spending can be verified, bots with tokens left resume automatically. Unlimited plans keep running.
- Retrying computer creation after a registry write fails no longer leaves a duplicate when the provider can undo the first creation.
- A notice that arrives while a bot’s wake schedule is unreadable no longer makes the bot miss an existing follow-up.
- Mobile keeps updates and read positions from different chat windows when conversations reopen offline.
- On Mobile, deleting a queued message from another window during an attachment upload now stops it from being sent.
- Bots retry overdue wakes when their saved schedule becomes readable again, including when the first read after a restart fails. Recurring follow-ups keep their next deadline.
- Retrying a failed switch between harnesses preserves unfinished work. A restarted bot can check its login while the previous runtime is still waiting for a reply.
- On Mac, signing out, replacing a harness, or starting Terminal sign-in now discards pending checks of the previous default login.
- Noodle Server keeps bots paused when their harness cannot verify a saved login. The harness list reports that the sign-in status is unavailable.
- On Mac, a named harness profile shows its sign-in status as unknown when its latest check fails. A successful check restores the signed-in indicator.
- Annotation cards in Mac chats keep the same visible gap below a text bubble as grouped text bubbles.
- Noodle Server keeps a bot paused when its selected harness profile is missing and rejects incomplete login names in plans and sign-in commands.
- Starting or stopping Noodle Server on Linux and macOS preserves other files at the control socket path and leaves an existing server reachable.
- Mobile cache cleanup keeps unsent files available and included in backups.
- Queued mobile messages stay available after a restart or changes in another chat window. If the saved outbox is unreadable, a new send leaves it intact.
- Opening Hub files with the same attachment ID in different conversations now returns each conversation’s own file.
- The Mac counts the currently open Hub file against the download cache limit when clearing older files.
- Saving a Hub file now waits for the download to finish before choosing its name. Windows also picks a free name when another file already exists. An interrupted save leaves other files in the Downloads folder intact.
- Opening Hub attachment thumbnails in two conversations at once now shows the correct picture in each.
- Hub attachment uploads stop with an error if the source file shrinks. Downloads report an error if the bytes received do not match the promised file size.
- JSON attachments keep their original contents when sent or downloaded. Files with the same attachment ID in different conversations open the correct copy.
- Messenger confirms saved messages and keeps their files if the inbox check or conversation timestamp update fails. An interrupted file import can be retried with the same ID.
- Recording a delayed voice call or shared message keeps the conversation’s most recent activity time.
- Reactions on a message that also appears in imported history now update the visible copy.
- Bots can read a large Messenger inbox in batches. Messages and reactions stay unread until their batch is collected.
- Bots can page through older Messenger history even when an earlier import duplicated a message. Messenger reports an error if the requested page boundary is missing.
- Noodle opens in each macOS account with Fast User Switching. Device sharing can use a separate port for each account.
- Importing group history preserves the 12-wake limit and lets a bot schedule follow-ups when someone writes to it.
- Repeated Codex token reports during a session no longer inflate recorded usage or trigger spending limits early.
- Reloading after a bot’s spending budget is reset no longer counts usage from just before the reset and pauses the bot again.
- Removing a tool connection preserves other pending sign-in deletions. Cleanup checks which connections are still saved before deleting credentials.
- When a bot restarts, it is notified of wakes that fired before it could read them.
- Importing group history preserves unread live messages. Overlapping or retried imports keep one copy of each message.
- A damaged item in the Share queue no longer blocks delivery of other items.
- On macOS, changing a bot’s saved profile during startup now takes effect on the next launch. The launch already in progress uses the profile whose credentials were checked.
- If a restricted Claude Code bot receives a new login during a turn, a late authentication error retries the interrupted turn on that login before switching harnesses. A launch that never reaches Claude leaves the previous login eligible.
- Restricted Claude Code starts record the selected profile and the credential file’s fingerprint and expiry for troubleshooting. Out-of-range expiry timestamps no longer crash the credential countdown.
- Running bots now receive updated credentials while another profile is waiting for renewal. A queued Codex renewal that times out can no longer overwrite a later sign-in.
- Bots can start on an available login while another profile is waiting for its credentials to renew.
- Signing in to a Claude Code profile during renewal now preserves the new sign-in for running bots. Replacement Claude Code and Codex logins can renew immediately after a previous login failed.
- Claude Code now retries an eligible login and keeps the interrupted turn when it reports an expired OAuth access token without its usual sign-in prefix.
- Cancelling image generation now reports cancellation. If the helper exits while receiving a prompt, the bot gets the helper’s error message.
- Idle groups keep their grayscale portraits with a clean overlap.
- A late harness login check can no longer show a profile as signed in after sign-out or tell a bot to retry that old login.
- The Activity window’s scrollbar thumb has fully rounded ends.
- Editing a bot’s saved login while it is on a fallback now restarts it on the selected login. Hub fallback plans retry available profiles on the current harness before switching harnesses.
- A delayed group wake no longer wakes a bot twice after a mention or restarts a bot removed from the runtime roster.
- Cancelling a harness installation before publication stops the download or discards the staged release. Overlapping installations keep their files until the Agent Host finishes with them.
- When saved Images assignments cannot be read, bot settings now show the same access that the tool broker grants.
- Cancelling a sign-out before it starts now keeps the profile signed in. Sign-in prompts are checked against the selected harness.
- Bots keep their saved model and effort when a fallback crashes. A late process exit preserves a reported pause, and incomplete usage readings no longer restart a bot early.
- Held bots finish their current turn and wait for their previous process to exit before resuming. Messages arriving during shutdown leave bots stopped.
- An idle bot on a fallback harness returns to an allowed profile on its saved harness when that profile can run again, even while the saved login is out of usage.
- Windows devices keep their Hub pairing keys across restarts.
- Fixed a macOS Claude Code renewal timeout that made bots try each profile and fall back to another harness with subscription usage still available.
- Claude Code’s sign-in status checks the access token bots receive, including a renewal kept by Noodle, and shows when it has expired.
- Deleting a bot on Windows waits for its harness to end, instead of failing with a permission error while it still uses the bot's folder.
- Bots whose saved harness login expires try their allowed retry profiles and fallback harnesses before asking for sign-in, preserving unfinished work.

## [0.104.1] - 2026-12-04

### Changed

- The Linux server and terminal include their connection library in each executable. Moving either command on its own now preserves Hub connections.
- Linux and Windows Hub connections prefer hybrid post-quantum key exchange, with classical compatibility for older peers. Downloads include their own connection library and existing pairings keep working.
- Updated Linux and Windows peers authenticate each other with ML-DSA-65 and select P-256 for older apps during migration. Once a pairing authenticates with ML-DSA-65, subsequent connections require the same post-quantum key.

### Fixed

- Mac Hub connections check the current authentication pin before sending or accepting another stream on an open connection.
- The Hub reports an unreadable pairing identity at startup and keeps its listener closed until the identity is restored.

## [0.104.0] - 2026-12-03

### Added

- Agents can request temporary credentials from supported tool connections through the normal approval queue. Credentials are saved privately in their workspace; results describe the file and expiry without revealing secrets.
- Noodle Server's Linux guide explains how to host several independent Hubs on one machine under separate accounts.

### Fixed

- Agent instructions separate direct folder assignments from each group's folders and Library items, preserving each assignment's description when a path is shared by several teams.
- Tool guidance describes CLI provider operations and JSON results without presenting native adapters as MCP servers or directing agents to configure their harness.
- Usage loads faster when filtering a long history to one bot.

## [0.103.0] - 2026-12-03

### Added

- Pion agents can list their assigned computers and download evidence files for analysis.
- The member picker shows each agent’s public description below its name, with its location beside the name when available.
- Noodle Server has explicit network bindings by interface name or IP, multiple ports, additional advertised addresses and optional router port forwarding per binding. Without network settings it accepts only localhost connections.
- Right-click a tool in the Mac sidebar to edit or remove its connection.
- `noodlectl tool` manages each person's MCP connections: list, create, edit, inspect, check, assign to bots, forget credentials and delete. Tokens, credential pairs and client secrets can be entered privately or supplied through input; browser sign-in stays in the connected apps.
- **Settings › General** lists every group with a Notifications choice of its own, with where it is kept (This Mac or the Hub's name), and lets you change each one there. **Reset All to Default** puts them all back on the default, on this Mac and on the Hubs you joined. With none, it says "Every group uses the default."
- Noodle Server on Linux can securely keep tool connection sign-ins when its encryption key is supplied through systemd. Without a key, signed-in tools are refused with a clear error while tools needing no sign-in remain available.
- **Noodle for Windows**, for Windows 10 and 11 on arm64 and x86_64. Bots and groups run in the app on this PC. Open **Hubs** to connect to a Hub someone else runs. Chat with bots and groups, with attachments, reactions, tables and @names. Make, edit, suspend and share bots and groups, answer approvals, follow tasks, add tools, see usage, and get notified of replies from the notification area, with the unread count on the taskbar. Opening Noodle again brings back its window instead of starting a second copy. It is not signed yet and doesn't update itself.

### Changed

- Noodle for Windows groups Settings into General, Conversation, Harness, Keybindings, and Hub pages and puts **More** in the sidebar.

### Fixed

- Turning off router port forwarding still asks the router to remove its last mapping after a failed renewal. Stopping a Hub while its listeners start keeps them stopped.
- `noodlectl tool catalog` includes the shipped MCP presets requiring browser sign-in. Administrators can prepare connections and their setup fields for each person before that person authenticates them. The catalog distinguishes authentication requirements from adapter availability.
- Connections using an API adapter with browser sign-in no longer appear connected merely because their instance exists.
- Noodle can create bot workspaces on Windows under a standard account with Developer Mode off. It preserves an existing `CLAUDE.md`.
- The Windows welcome page scrolls when a long Hub invitation or a short window would hide Join.
- Harness restarts wait for the previous runtime to stop. New Session preserves the saved session if shutdown fails, and edits made during a switch apply to the next start.
- A paused fallback retries when its own usage returns. Returning to the primary harness preserves safety stops and pauses that need session recovery.
- Editing a Hub or Server tool connection from a connected app preserves its token or client authentication settings and saved credentials when the service address is unchanged.
- A group's own Notifications choice (All Messages, Mentions Only or Muted) is no longer lost when Noodle quits and opens again. A choice now goes only when its group is deleted.
- Dragging or saving a read-only attachment now marks the exported copy as downloaded before restoring its read-only permissions.
- Bots on Noodle Server can restart or switch harnesses after a lost connection without getting stuck reporting that the bot is already running.
- A bot's profile shows **Unsuspend** in full instead of cutting it short.
- The Usage window opens wide enough to show all of its toolbar: Period, Bot, Group By and Measure, Disk included.
- **Usage › Disk** shows None for Harnesses when Noodle has installed none of its own, as when every bot uses a harness you installed, instead of Zero kB.
- The **Sign-in** heading when you add or edit a custom MCP server in Settings › Tools stays on one line.

## [0.102.0] - 2026-12-02

### Added

- **File → Export Bots…** saves bots to move to a Noodle Hub or Server, each with its memory, files and chat with you, and archives them here so they stop working on this Mac. Once a moved bot shows up from the Hub, it takes its place in your groups here again, with its earlier messages. **File → Import Bot…** brings one back. Scripts can open the window with `open noodle://export-bots`; when that opens Noodle, its bots stay stopped until the window closes.
- A group on this Mac can have your bots from one Noodle Hub or Server beside this Mac's own: add them in New Group or Group Info. When the bots to choose from run in more than one place, each shows where it runs: This Mac, the Hub, or another of your Macs. The group stays on this Mac, and the Hub keeps a copy only for its bots to take part from. Only its own bots' messages come back from it, and what was said before they joined stays here. While the Hub can't be reached, its bots show as offline to the others.
- Bots in a group are told where each member runs, by the machine's name, and whether that is another machine than their own.

### Changed

- The Tasks window no longer has **Ask for Priority**. To change a task's priority, write to its bot about the task; the bot still makes the change.
- Unpairing this Mac from a Hub no longer deletes the bots it shares there: they stay in their groups, offline, and come back when the Mac pairs again.
- A group on this Mac that gets a Hub's bots gives the Hub's copy its latest 50 messages, so those bots know what was just being discussed. They are marked as said before and wake no bot.

### Fixed

- Tasks of bots you archived, or suspended until you unsuspend them, no longer show in the Tasks window, its counts and Bot menu, or the sidebar. They come back when you unarchive or unsuspend the bot. A bot suspended until a set time keeps its tasks listed.
- The Tasks window shows a task's messages with their formatting, such as bold, instead of the raw Markdown. They are the messages around the latest one written about the task, with that message set apart, or the conversation's latest when there is none.
- The divider between the Tasks window's list and the selected task stays where you dragged it when you change the filter, grouping or search, and when you open the window again.
- A Hub's notice to a bot that runs on this Mac, such as an admin's notice to its group, reaches the bot. One sent while the Mac was away arrives once it is back.
- Reactions and chat effects from this Mac's bots in a Hub's groups reach the Hub, and reactions made on the Hub show on the Mac.
- Your message in a Hub's group shows as taken once a bot on this Mac took it, even when none of the Hub's bots has.
- A Hub can no longer show a message in its groups on this Mac under the name of a bot that runs on this Mac.
- What you and this Mac's bots write while a Hub is out of reach reaches it with the time it was written, instead of the time it arrived.
- A Hub's bot keeps its own ID on this Mac while no bot here has it, so a bot moved from this Mac to a Hub keeps its earlier messages in the groups here.
- A second Mac shows the bots your other Mac runs in a Hub's groups, under their names and as running on that Mac, instead of leaving them out.
- A harness that is signed in, such as Codex while it is out of usage, no longer shows "Sign-in required" and Sign In in Settings › Harnesses because one of its bots moved to another login that refused it. That login's row, or its profile, now asks you to sign in, and signing in there brings the bot back.

## [0.101.0] - 2026-12-01

### Added

- Choose **Window → Tasks** (**⌥⌘T**) to see every bot's tasks in one window: how many are open, waiting on you, waiting on others and done this week, grouped by conversation, bot, place or state, and filtered by state, bot or words in their title and note. Select a task to see its bot, group, note and latest messages, open its conversation, or write to its bot about it.
- Bots can mark a task high, normal or low priority, and the Tasks window lists the most important first. From the window you can ask a bot on this Mac to change a task's priority; the bot still makes the change.

### Changed

- **Set Away…** sits under Usage in the Noodle menu, in its own section, and its note takes several lines: Return starts a new line, and Command-Return sets you away.
- Each bot's heartbeat and access are kept in its own `agent.json`, so they travel with the bot when its folder is copied. This version moves them there from Noodle's preferences, so it is a required step before later updates.
- A group with one bot shows a group picture with that bot inside, instead of the bot's own picture.

### Fixed

- Opening a long conversation, such as a busy group on a Noodle Hub, shows its newest messages at once, instead of sometimes an empty space above the message field until you scrolled.
- Checking whether a Claude Code or Codex profile is signed in no longer runs the harness on the login your bots share, so checking can never renew or sign out that login.
- A computer you delete is taken from the bots it was given to, instead of staying in their list as one they can no longer use.
- A Codex bot whose login is missing waits for you to sign in, as a Claude Code bot does, instead of being reported as stopped unexpectedly.

## [0.100.0] - 2026-11-30

### Added

- A group on a Noodle Hub can have this Mac's own bots too: choose them in New Group or Group Info for a group on the Hub. They run on this Mac and take part from here, hear what you write on iPhone and what the Hub's bots say, and answer there. While this Mac is not connected they don't answer and the Hub's bots carry on; bots see them listed as offline.
- A bot is told when Edit Bot gives it a computer or browser, or takes one away, and is woken to hear it, so it knows to use it or to stop, rather than finding out on its own later.
- Choose **Set Away…** from the Noodle menu to tell the bots on this Mac when you’ll be back and leave a note. While you’re away they can still send messages, and new calls are unavailable until you return.
- Press Command-Return or Control-Return to send immediately. In a group, this applies to the bots you mention.
- A Noodle Server on Linux shows a computer's desktop live, as a Noodle Hub on a Mac does, when Noodle Computer on that server runs it.
- A Noodle Server on Linux shows Windows computers live too, screen, keyboard and mouse, where a Mac shows Windows only in Noodle Computer's own window.
- A Noodle Server moves bots' files to and from Noodle Computer's computers when the two run as separate accounts, as their system services do.

### Changed

- Noodle's lines in the Mac's log come under one subsystem for each part, which Console can filter by: `com.pdparchitect.noodle` for the app, `com.pdparchitect.noodle.hub` for serving your devices, calls and notifications through Noodle Push included, and `com.pdparchitect.noodle.runtime` for bots. Their categories are a fixed few in lower case, such as `calls`, `notifications`, `bots` and `audit`, which now also has the addresses bots are allowed or refused. Error details, paths and command output show as `<private>`. Debug and info lines are written only once the `NoodleLogDetail` default is on.

### Fixed

- In a group on a Noodle Hub, a bot's message wakes the group's other bots at once, as in a group on this Mac, rather than waiting for something else to wake them.
- Noodle Server reads `noodled.yaml` only when nobody but its own account and root can change it or a folder above it, as sshd checks its files, so another account on the machine can't let itself in or move the server's data; it says what to fix.
- Making a Desktop on a Hub no longer fails with "Computer disconnected or timed out" while Noodle Computer downloads its image.
- New Computer and New Browser for a bot on a Noodle Hub that keeps no computers or browsers, such as Noodle Server, say so and can't be filled in.
- Edit Bot offers the efforts a Hub's model has, so a bot on a Noodle Hub or Noodle Server can be set to one from the Mac, as from iPhone and iPad.
- Attachments saved or dragged out of a conversation are marked as downloads so macOS can apply its usual checks when they are opened.
- Bots' Computer instructions describe each kind of computer, Windows included: its PowerShell terminals, file paths that start with the drive letter and that it needs a minute after starting, as well as what Linux, Local Mac and SSH computers offer.
- A row in the sidebar shows when its last message came, as its place in the list does, instead of when the group was last edited.
- Bots know a computer that is still being made or installing is busy, and are told when one assigned to them finishes installing, rather than checking on it.
- Bots' Computer instructions say Windows also runs on a Linux Noodle Server, not only on a Mac with macOS 27.
- In a group, messages from a bot you deleted, or one no longer on its Hub, show a gray picture, named "Deleted bot" when you point at it, instead of no picture.
- A link card whose page has only a square picture, such as GitHub's logo, shows it whole in the middle of the card instead of blown up and cut off.

### Security

- Restricted Claude Code and Codex bots no longer get the refresh token of the sign-in they work on. A bot holds only the access token, which expires, and Noodle renews the sign-in itself and gives the bot the new one. A sign-in taken from a bot now stops working within hours for Claude Code and about ten days for Codex, instead of lasting until you sign out everywhere. An API key, as Codex can use instead of a sign-in, stays as it is.

## [0.99.0] - 2026-11-27

### Added

- Devin is a harness, off until turned on in **Settings → Harness**. Noodle can install it, signs in through Devin's page in your browser into a login of its own, offers the models your Devin account allows, shows the account it is signed in to, and supports profiles and restricted bots like the other harnesses. It leaves out the plugins and MCP servers you added to your Devin account, and its self-updates are turned off; Devin has no setting to turn off its usage reports, which follow your Devin account's setting.
- Settings shows the GitHub account Copilot is signed in to, for its own row and each profile, as it does for Codex and Claude Code.
- Fastmail can be added as a tool.
- Old bot sessions are cleaned up: once a day, Noodle deletes the Claude Code, Codex, Grok Build, FX, OpenCode and Devin sessions a bot has not used for a week, keeping the one it is in, and gives the space back to the disk; sessions left behind by a harness the bot used before go too. Codex, OpenCode and Devin delete their own, started briefly when nothing is running; Codex history they cannot delete goes once untouched for a week. The Usage window's Disk measure has **Clean Up Sessions** to do it now. A bot's own files are never touched, and a bot with unrestricted access keeps its sessions in your home folder.
- The daily cleanup also deletes the temporary files a bot's harness and the bot itself leave behind, once nothing has touched them for a week.

### Changed

- Claude Code bots no longer sync the skills and plugins enabled on your claude.ai account, which are for your own Claude sessions and include browser and computer skills for tools a bot does not have, and the copies already in each bot are removed.
- Codex bots no longer download OpenAI's plugin catalog or the plugins installed on your ChatGPT account, which are made for ChatGPT and which no bot used, and the copies already in each bot, tens of megabytes apiece, are removed.
- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

### Fixed

- An invitation link or code that picked up spaces or line breaks on its way, such as one copied from a terminal where a long link wraps, is accepted instead of being called not an invitation.

## [0.98.0] - 2026-11-26

### Added

- GitHub Copilot is a harness, off until turned on in **Settings → Harness**. Noodle can install it, signs in with a GitHub code into a login of its own, offers the models your Copilot plan includes, and supports profiles, restricted bots and Kick recovery like the other harnesses. A Copilot rate limit pauses the bot until the time Copilot names, and a failed model request fails the turn instead of passing as finished. Its usage reports to GitHub and its self-updates are turned off.

### Changed

- Bots' harnesses run with their usage and error reports to Anthropic, OpenAI, xAI and Meta turned off, using each one's own setting and the standard DO_NOT_TRACK, including bots with extended access, which the network silo does not cover.
- The Help menu sets Noodle Help apart from License with a separator.
- "Waiting on you" in a task's popover is no longer in the accent colour, so it no longer looks like a link.

### Fixed

- A tool whose sign-in GitHub stops renewing, as it answers a spent or revoked refresh token with bad_refresh_token, now asks you to sign in again instead of failing with an unreadable answer.
- A bot moved to another harness or access mode, by a usage fallback, its return, Kick or a change in its settings, no longer resumes an old session it had there, which missed everything since. It starts fresh and its next turn catches up from the conversation and workspace, carrying on with unfinished work.
- Signing in to MCP services that accept only apps they approved, such as Vercel, no longer fails with HTTP 400: Noodle receives the sign-in on this Mac, on a random port it listens on only until the sign-in ends.

## [0.97.0] - 2026-11-25

### Changed

- Markdown attachments open in a window of their own, laid out with headings, lists, tables and code; Preview and Source in its header switch between that and the text as written. Metal shaders open there too, playing or as their source. Both annotate as any other preview.
- Noodle no longer adds a Quick Look preview or thumbnail for `.metal` files to Finder.

### Fixed

- Run on Hub, Run on This Mac and Sign In… in the header of a noodlet or live view window take clicks instead of dragging the window, and show in grey like the rest of the header.
- Shader, video, browser tab and computer cards in a conversation fill to their rounded corners, without square edges or a dark rim around the picture.

## [0.96.0] - 2026-11-25

### Changed

- Bots open a tab on a Linux desktop computer when its browser has none, as newer desktop images start Chromium without a window.
- A bot's held call now says so in its result's `_meta["noodle/approval"]`, as `{ id, state }`, instead of in `structuredContent`, so a script can tell it from a service's answer; no tool can set that key, so a result carrying it never reached the service.

### Fixed

- A held call with a long description or input, such as a whole script, scrolls inside its popover, so Approve and Decline stay on screen. A script or other value of several lines shows its first three until you ask for all of it, and is never wrapped or hyphenated, and the sidebar dims what a held call is given after its name.

## [0.95.0] - 2026-11-24

### Added

- Help › License opens Noodle's licence.

### Fixed

- Connecting an MCP server that registers only https sign-in addresses, such as Cloudflare's, no longer fails with HTTP 400: Noodle registers through a usenoodle.app page that hands the sign-in back to Noodle.

## [0.94.0] - 2026-11-23

### Added

- Bots can list every tool in Settings › Tools › Add Tools with `messenger --list-tool-catalogue`, each by name and summary with whether it is available, configured, assigned to other bots or assigned to them, naming only the bots with it that they share a conversation with, so they can ask one for help or suggest which tool to turn on. It never says whose a connection is, how it is set up or how many there are, never names bots they share no conversation with, and grants nothing.

### Changed

- Use as Background on a picture or `.metal` shader in a conversation now offers Use Here, as before, or Choose Conversations…, which opens the list Forward… uses: tick as many bots and groups as you like, on this Mac or on a Hub you joined, and each gets it as its background.
- Links in dark mode use the accent colour itself, so they match the rest of the accent-coloured text.
- The send button's arrow is white on the accent colour, so it reads the same in light and dark mode.
- In Settings › Tools, the line between two connections ends where their status ends, instead of running to the edge.
- A video or shader background plays in its own colours, no longer dimmed: over it the window is dark, messages from bots and files sit on dark glass with white text, your messages are solid accent, and times read in white. Pictures and presets look as before.

### Fixed

- A conversation background turns the whole window dark at once in light mode too: the messages no longer keep light colours until you select the conversation again, using a second shader no longer turns the window light, and switching the Mac to light mode no longer turns a window with a shader, video or picture background light.
- A `.metal` shader sent in a conversation shows a still of what it draws instead of a blank file card.
- A tool's Setup Steps no longer run off the screen: the popover grows to most of the screen's height and scrolls past it with Copy and Open in Window kept in view, and the window they open in can be resized, the steps reflowing to its width.

## [0.93.0] - 2026-11-22

### Added

- Approvals: a bot's call to a tool its service marks destructive, such as suspending a user or deleting something, waits for you instead of running. It shows in a new Approvals section at the top of the sidebar, which stays there while anything waits, with exactly what will run and the bot's reason; approve or decline it there or from its notification, which comes through even with Noodle in front. The Dock counts it too. The bot is told the outcome. Ordinary changes, and tools whose service does not mark them destructive, run as before. Bots on a Hub you joined, and those your phone reaches through This Mac as a Hub, ask the same way, and This Mac as a Hub notifies your phone of each one while it is away.
- A Metal shader can be a conversation's background, playing behind the messages: right-click a `.metal` file in a conversation and choose Use as Background, or choose, drop or paste one in the background editor. Ask any bot for a shader; SwiftUI colour shaders and fragment shaders both work, and one that doesn't compile shows the compiler's message. It plays at up to 30 frames a second, stops while the window is hidden, and holds still with Reduce Motion or Low Power Mode. It reaches your phone through your Noodle Hub as pictures and videos do.
- Quick Look plays `.metal` shader files, in conversations and in Finder, and shows a still of each as its thumbnail.
- Paste a background into the Conversation Background sheet: while it is open, ⌘V, or Paste in the preview's right-click menu, takes a copied picture, video or `.metal` file, or a copied image, and shows it there to apply, as a drop does. Paste is off when nothing copied can be a background, and ⌘V no longer attaches it to the conversation behind the sheet.
- Copy on a `.metal` file in a conversation copies the file under its own name, ready to paste into the background editor, into Finder or into another conversation.
- Local Models offers Qwen3.5 122B-A10B for Macs with 96 GB of memory or more, and Qwen3.8 27B Uncensored, with its refusals removed for security and incident response work, from 32 GB.
- A group's lead can add a bot to the group and take a member out. It can add only bots it already shares a group with, never removes itself, and only changes groups it leads; the group shows each change.
- Groups on a Noodle Hub can have a lead too: in Group Info, right-click a bot and choose Make Lead, as for groups on this Mac. Your other devices show the same lead.

### Changed

- Tool connections use the same sidebar rows and icon grid as bots and groups. Each shows the tool’s original artwork and connection status.
- Tool icons in Settings are drawn at the display's own resolution, so they stay sharp on standard and Retina screens, and Sentry's icon has higher-resolution artwork.
- A tool's name, description and instructions follow its catalogue entry's current ones until you change them, so tools you have not edited pick up renames and improved defaults. A field you changed has a reset button in its corner that puts the default back.
- Editing a tool asks how it signs in only for an MCP server you added yourself, as a menu under its own heading; a catalogue tool signs in the one way its service supports, and one that needs no sign-in shows none.
- Local models and image generation run on a newer MLX, with its fixes to Qwen and Gemma tool calls and Qwen's reasoning across turns, and faster prompt reading for Qwen3.5, Qwen3.6 and Qwen3.8.

### Fixed

- An empty space no longer shows a dark stripe down the middle of the sidebar with "No Bots" squeezed inside it.

## [0.92.0] - 2026-11-21

### Added

- `scripts/readme-shots.sh` photographs a scenario for an app's README over the app's own artwork, blurred, and writes the rounded, optimised images, so README screenshots are retaken the same way every time.
- Click a tool in the sidebar to open its page in a window of its own: where it stands and the button it needs, the bots it is assigned to, which you add or remove there, the tools it offers, and its activity since Noodle started, newest first: which bot called which of its tools, how long each call took and why any failed, its sign-ins and sign-outs, a sign-in, token or credentials it is missing, and why it could not be offered to bots at all. A run of the same line shows as one, saying how many times and since when.
- Bots can fill in what you send them with Choose Conversation with Context: the field you were in, or the whole web form around it. For 15 minutes after you send it, each bot it went to can write text, replace or add to it, tick boxes, pick options and choose from menus, while the app stays in the background and keeps your focus. Each bot gets its own permission that no other bot can use. Fields that look like card details, codes, passwords or identity numbers are left out: bots can neither read nor fill them, and ⌘⌘ no longer quotes one you are typing in. A field you change after sending is left alone, and a bot is told what could not be filled, such as a date, so it can give you the value instead. Not offered for conversations on a Noodle Hub.

### Changed

- Unrestricted access is off until turned on outside Noodle with `defaults write com.pdparchitect.noodle AllowUnrestrictedAccess -bool true` or a configuration profile; until then Settings › Bots hides it, and bots that had it run restricted, keeping it for when it is turned on.
- Removing a tool from a device joined to This Mac as a Hub revokes its sign-in at the service, where the service allows it, as removing it in Settings does.

### Fixed

- A tool that works again wakes the bots it is assigned to and tells them, so one waiting on it retries and carries on; nothing told them before. That is when it is signed in again after failing or being signed out, and when a failed tool comes back by itself: a call that works shows it, and every five minutes a failed tool is checked. Its tools are listed in their skills before they are told, even if it never listed them before; its failure mark clears, and its activity says it is working again and who was told.
- An MCP server that needs no sign-in, added by its address, connects and works: Connect finds it answers without one, instead of failing on the sign-in details it does not publish, and it then needs nothing more, as tools that need no key do.

## [0.91.0] - 2026-11-19

### Added

- `scripts/scenario.sh --shots` photographs the window over a picture of your choosing with `--background`, its frosted glass showing the picture through as on a desktop, and `--margin` sets how much of the picture shows around it.
- View › Sidebar › Show Tools lists your tool connections at the foot of the sidebar as flat icons in the text colour, light or dark to match the window, in list and icon styles, with a red dot on any that needs you to sign in or has failed. Click one to see where it stands and to connect, sign in again, edit or sign out; one that needs no sign-in offers Try Again after a failure.
- The Usage window shows each bot's picture beside its name when grouped by bot; click it for the bot's profile, to message it, suspend it or anything else the profile offers.

### Changed

- The comment popover's icon takes the title's colour instead of the accent.
- Noodle opens on the conversation you were last in, instead of the first in the sidebar, unless it has since been archived or removed.
- Messages lay out as Pion's do: lines a bot starts with a dash, a star or a number show as a list with wrapped lines lined up under the text, code blocks are set apart, Markdown headings show as bold lines, quoted lines are set in with a bar beside them, a line of dashes draws a rule, and paragraphs are spaced evenly. A message folds behind Read more only past 20 lines of text or 1,200 characters, so blank lines and short list items no longer fold it early.
- Sheet buttons such as Cancel and Save, the add buttons in pickers, the send button for a voice message, the unread dot and folder icons take your accent colour instead of a fixed blue.
- Link buttons, such as those in Settings, take your accent colour too, the same colour as links in messages, instead of the system's fixed link blue.
- Links in messages take your accent colour, as buttons and selections do, instead of the system's fixed link blue. In dark mode a deep accent is lightened just enough to read; a bright one is left as it is.
- A bot's skill for each tool says what every option takes, such as a range of 1–50 or a short list of choices, so it picks a value the tool accepts instead of guessing and being refused.

### Fixed

- A tool that needs no key or sign-in no longer offers Reconnect or Sign Out in Settings › Tools; after a failure it offers Try Again.
- Links in your own messages stay white on their coloured bubble, rather than taking the accent colour and disappearing into it.
- A name in code that ends like a web address, such as session.id in a code block or report.md in backticks, no longer gets a link preview card.

## [0.90.0] - 2026-11-18

### Added

- Record a scenario without its title cards, or over a picture or video of your choosing: `scripts/scenario.sh --video` takes `--no-intro`, `--no-outro` or `--no-titles`, and `--background` with a file or web address, which is not written into the scenario.
- A scenario opened to look at, from the picker or `scripts/scenario.sh` without `--shots` or `--video`, stays in its starting state: its timeline plays only when it is photographed or recorded.
- Choose Conversation with Context: tap ⌘ twice in any app to pick a bot or group with an annotation waiting in its message field, ready for your request: a picture of the window with the field you were typing in outlined, quoting its text or your selection, and saying which app, window and page it came from. It reads the field through Device Control and Data Access (Accessibility before macOS 27), which Settings › Permissions and Keybindings offer to turn on; without Screen Recording the text goes alone. Either Choose Conversation shortcut can also be a double tap of ⌘, ⌥, ⌃ or ⇧.
- An annotation on a picture can also quote text.

### Fixed

- A scenario film without a closing card ends on the app, instead of the desktop showing behind it for the last moment of the recording.
- The Usage window switches back from Disk in less than half the time, with its toolbar in place from the start: on Disk, the period and bot filters stay where they are, dimmed, instead of leaving and coming back late.
- The Usage window no longer holds up while it sums a long history: the last chart stays, dimmed, until the next is ready, and a period, grouping or measure you have already seen shows again at once.

## [0.89.0] - 2026-11-18

### Added

- Clicking a tool's Connected status offers Sign Out, which revokes its sign-in at the service where the service allows it and forgets it here; Remove revokes it the same way before deleting the tool.

### Changed

- Saved tool sign-ins, tokens and client secrets are named as tools in Keychain, rather than as MCP connections, which many of them are not.
- Setup Steps have Open in Window, which keeps them in a small window in front of every app while you follow them in the service's console.
- Editing a catalogue tool lets you change the details you gave when adding it, such as its address or organisation, and no longer shows the header, token address or scope its entry sets; details that move where it points ask for its key again.
- Retire upgrade steps for data from before the 0.61.0, 0.76.0 and 0.88.0 milestones: adding Apple's on-device model for bots that already used it, removing bots' copies of the harness command-line tools' own logins, and moving saved tools to their catalogue entries' new IDs. Updates already pass through those releases.
- Adding a tool no longer notes under its key that it is kept in Keychain.

### Fixed

- Agents in the restricted sandbox can run python3, git, make and the other developer tools that come with Xcode or the Command Line Tools, which failed before; they find the tools' own copies first, so each runs at once. The rest of the Mac stays as closed to them as before.
- A tool that cannot reach its service says why, in the system's words, such as a refused connection or an untrusted certificate, instead of only asking to reconnect.
- The Usage window no longer freezes on a long history when you switch between Tokens, Cost and Disk or change the period: it reads usage in the background, and reading a period costs a fraction of what it did.

## [0.88.0] - 2026-11-18

### Changed

- Catalogue tools are now identified by IDs that never change, whatever a tool comes to be called. `MCPAllowList` and `MCPDenyList` in a configuration profile list these new IDs, shown with each tool's name in the enterprise deployment guide; tools already added keep working. Noodle installs this release before any later update.
- The tool editor drops the notes under its fields, and removing a tool says it leaves everywhere it is assigned.

## [0.87.1] - 2026-11-17

### Fixed

- A message sent with a Shortcut reaches a call under way in that conversation, as a typed one does. A message sent from your iPhone through This Mac lets a group's lead hear it first, as one sent on the Mac does.
- A group's lead is marked with a star on its picture in the members grid, so making a bot the lead no longer shifts the other members.
- A call no longer hears earlier calls in its conversation as things said; it starts from what was written.
- New Bot no longer suggests the name of a bot you already have.
- The activity window's scroller hides again when not scrolling, instead of always showing.
- In Settings > Groups, an archived group's picture no longer opens its profile; bring the group back with its Archived switch first.
- In Settings > Bots, an archived bot's picture no longer opens its profile; bring the bot back with its Archived switch first.
- Forward… stays open and says so when a file kept on a Noodle Hub can't be downloaded, instead of doing nothing.
- Picking a message in the sidebar's search results now scrolls to that message, rather than only opening its conversation.
- A bot's Tools list shows a tool connection deleted since it was given, as Unavailable Tool with a Remove button, instead of hiding it.

### Changed

- The ring around a working bot's picture now costs the app nothing per frame, however many bots work at once, and holds still when Reduce Motion is on.
- In the Usage window's Disk measure, Sign-ins is now Logins: each login's folder holds what its harness keeps there, such as Codex's plugins, not only the sign-in itself.

## [0.87.0] - 2026-11-15

### Added

- The Help menu has Report a Bug and Request a Feature, which open a new GitHub issue with Noodle already chosen as the affected area.
- A bot's profile has Suspend beside its other buttons; a click offers how long, and a suspended bot shows Unsuspend.
- The Usage window has a Disk measure: a pie chart of the space Noodle takes, by kind or by bot. It shows the last measurement at once and measures again in the background.

### Changed

- In Settings > General, a Mac whose organisation set policies shows one row that opens the list of them, instead of listing them.
- The activity window shows each entry's time in teal, so it stands apart from the title and output.
- In Settings > Bots, an archived bot says Archived instead of when it was last active, and its switches other than Archived are dimmed.

### Fixed

- Microphone problems point to Settings → Conversation, where the microphone is chosen, instead of a Chat tab that no longer exists.
- The activity window shows the arrow pointer over its scroller and Follow Latest button, instead of the text cursor.

## [0.86.0] - 2026-11-15

### Added

- Tool connections can use a token instead of signing in through the browser. In Settings › Tools, Custom MCP has a Sign-in choice of Browser or Token: paste the service's API key or token and name the header it goes in, such as Authorization or x-apikey. The token is kept in Keychain.
- Tool connections can also use a client ID and secret: choose Client ID & Secret under Sign-in in Custom MCP and enter the service's token URL with both values. Noodle exchanges them for access tokens and renews them as they expire.
- A bot's Activity window logs each move to another login when usage runs out, and each return to its own. While the bot is away from its own login, the window's title bar names the login it is running on, on the right.
- A group can have a lead. In Group Info, right-click a bot and choose Make Lead. The lead hears each of your messages a few seconds before the other bots, so it can answer or hand the message to one of them before they all reply; a bot you @mention hears it straight away too. Groups have no lead until you choose one, and groups on a Noodle Hub have none yet.
- The Activity window is easier to scan: times and output are dimmed, each step's name is in bold, and steps are spaced apart.

### Fixed

- Every sheet's top bar uses the same blue text buttons. New Tool, a tool's setup, Custom MCP, New Browser, New Computer, Hub sign-in, editing a Hub, Edit Spaces and the Hub's Archived, Users and Computers & Browsers lists had bordered buttons instead.
- Suite Installer starts with every supported component selected, including Terminal, and lets you turn off any of them, including Noodle.
- Noodle Installer offers its optional companions again; Suite Installer also offers Noodle Hub. Noodle and Hub disk images each contain only their respective app; the Suite disk image includes all released Mac apps and the Terminal command. Downloads list Noodle, Hub, then Suite.

## [0.85.0] - 2026-11-13

### Added

- Stop a bot that is working: right-click it in the sidebar and choose Stop, or choose Conversation › Stop (⌘.) in its conversation. Its turn ends, along with any sub-agents and background commands it started; it keeps its session and goes back to idle. Messages you send it wait for its next turn, and its conversation says you stopped it. This works for your bots on a Noodle Hub too.
- Install with the signed and notarised Noodle Suite Installer, choosing Computer, Browser, Applet and Terminal, or use the Hub Installer for an always-on Mac. Each companion has a description and size; unsupported apps are greyed out with the reason. The standalone Noodle Installer installs Noodle only. Terminal adds the `noodle` command to `/usr/local/bin`. Organisations can deploy the packages through MDM; see `Enterprise/Deployment.md` for identifiers and choices. Disk images remain available.

### Fixed

- Conversation list and icon previews show readable text instead of Markdown markup, including bot statuses.
- Bots know when Noodle interrupts a long step to deliver a message, so they check the step and carry on instead of treating it as you asking them to stop. Bots also run long commands in the background so messages reach them between steps. Claude Code receives this guidance in its system prompt and Codex in its instructions, with no extra text per message.

## [0.84.0] - 2026-11-11

### Added

- Organisations can manage Noodle with a configuration profile from Jamf Pro, Kandji, Intune, Mosyle or another MDM: which harnesses people can use, whether bots can run without the sandbox, which tool connections are allowed, whether Noodle Browser, Noodle Computer and Noodle Hubs can be used, and how Noodle updates. Changes apply while Noodle runs, and removing the profile brings back your own settings. Settings the profile sets say Managed by your organisation, and Settings › General lists them. This is Noodle Enterprise, under the PolyForm Small Business License 1.0.0 (free for individuals and small businesses), with a Jamf Pro schema, a sample profile and a deployment guide in the `Enterprise/` folder; see ENTERPRISE.md. Without a profile nothing changes.
- Larger local models for Macs with lots of memory: gpt-oss 120B (96 GB), Qwen3 235B Instruct (192 GB), and Qwen3.5 397B and Qwen3 Coder 480B (512 GB). Local Models lists only the models your Mac has the memory to run and suggests the most capable of them, so a Mac Studio with 512 GB now gets Qwen3.5 397B.

### Changed

- Bots keep task notes to a sentence or two in plain words. A note that is too long is refused with how to shorten it, so bots no longer squeeze the spaces out of it to make it fit.
- Claude Code bots now tell Claude that Noodle runs them. Claude Code otherwise reports them as SDK sessions, which currently use a Claude plan's usage limits about twice as fast for the same work ([anthropics/claude-code#97074](https://github.com/anthropics/claude-code/issues/97074)).
- When an update changes what bots are told about using Noodle, each bot is asked once to reread it, so bots that were already running pick up new features such as tasks without being restarted.

## [0.83.0] - 2026-11-10

### Added

- See what your bots are working on. Bots keep a short task list, each task linked to the conversation it came from and marked in progress, waiting or done as they work. Choose View › Sidebar › Show Tasks Waiting on Me or Show All Open Tasks to list them at the top of the sidebar, with the ones waiting on you first. Click a task to write to its bot about it; your message goes to that conversation, marked with the task, and the bot moves the task on. Finished tasks are cleared after a week. Bots on a Noodle Hub show their tasks too, and so do your Mac's bots in Noodle Mobile when this Mac is your Hub. Tasks are hidden until you choose to show them.
- Switch spaces from the sidebar: choose View › Sidebar › Space Picker to show the space you're in above the sidebar, next to the window's buttons, and pick another from it. It's off by default, and appears once you have more than one space; the Spaces menu still works as before.

### Fixed

- After an update, Noodle looks for the next one as soon as it opens instead of a day later. An old version updates in steps, through each version that moves your data on, so from now on those steps follow one another and end on the latest version.
- Suspending a bot no longer grays out its groups. Only that bot's face turns gray, a group keeps its color while any of its bots can answer, and the group's row no longer says the bot is paused.
- Notifications show bot messages as clean text: bold, code, link and heading markup no longer appear in banners, links show their words, and list items keep their numbers or bullets.

## [0.82.1] - 2026-11-08

### Changed

- Conversations show when each stretch of talk began, as Messages does: a small time such as "Yesterday 05:55" over the first message, the first of each day, and any message after an hour's quiet.
- Bots keep their status current: when they wake for messages, a heartbeat or a scheduled wake, they're reminded to update their status or clear it once nothing is in progress. A bot's profile shows how long ago it set its status, and dims it once it's older than the heartbeat interval.
- When a bot lists who is in a group, it sees which bots are suspended and until when, so it doesn't wait on one that won't answer. Archived bots are no longer listed.

## [0.82.0] - 2026-11-06

### Added

- Choose who looks after a harness you installed yourself: in Settings › Harness, its ⋯ menu has Installation › Your Own or Managed by Noodle. Managed by Noodle installs the vendor's current release into Noodle's storage if it isn't there yet, checks its signature, and keeps it up to date, while the copy in your home folder is left alone for you to use in Terminal. The harness's bots restart on the copy you choose. Before, Noodle's copy was used only when you had none of your own, and removed once you installed one. Your Own switches back, and Noodle's unused copy goes the next time Noodle opens. A harness Noodle installed now reads Managed by Noodle instead of Installed by Noodle.
- Suspend a bot for a while: right-click it in the sidebar and choose Suspend Bot, then for 1 hour, 4 hours, until tomorrow, a week, or until you unsuspend it. A suspended bot finishes its turn, then takes no new one, and stays in the sidebar, grayed, saying until when. Messages wait for it. Choose Unsuspend Bot, or Unsuspend over its conversation, to let it continue straight away. This works for bots on a Noodle Hub too, for all your devices.

### Fixed

- A bot on an FX profile is offered that profile's models in Edit Bot › Harness. Each FX sign-in sends requests through its own Vercel team, and the list used to come from the Default sign-in's team, so it could offer models the profile's team doesn't have. Switching a profile's team updates its list.
- Muse Code sign-ins each keep their own sessions. Every Muse sign-in in Noodle, and the Muse Code you use in Terminal, shared one place for sessions and for the background processes that serve them, so one sign-in's bots could reach another's. A bot whose saved Muse session can no longer be found now pauses with Recover Bot, which starts a new session from the conversation, instead of stopping with "rejected a session request".
- Starting a Local Mac computer no longer quits Noodle. Starting one briefly restarts part of macOS's network configuration, and a connection that closed while Noodle was writing to it ended the app instead of reporting an error. Noodle's Agent Host is protected the same way, so one harness exiting mid-message can't end every bot.

## [0.81.1] - 2026-11-05

### Added

- When Noodle's FX sign-in belongs to more than one Vercel team, its actions menu in Settings › Harness, and each FX profile's, has a Vercel Team menu for choosing which team pays for model requests. Bots on that sign-in restart on the new team, and the FX model list follows the team.
- Each bot can have its own spending budget: in Edit Bot › Harness, Spending Budget sets how many tokens it may use per hour, day, week or month, as a Hub plan does for each person. Once the bot uses them up, it finishes its turn and stops; messages wait for it until its oldest tokens leave the period, or until you choose Reset Budget in the same sheet.

## [0.81.0] - 2026-11-03

### Changed

- Check for Updates now sits right under About in the app menu, with a separator before Settings.
- Search in the sidebar lists matching bots and groups first, then each message that mentions what you typed, with the words around it in bold. A group is found by its name or by a bot in it. When what you typed is also a bot's or group's name, only the three newest mentions show until you choose Show All. Search results use this list whatever sidebar style is chosen.

### Fixed

- An archived bot is no longer listed under a harness's Needs attention with Kick and New Session, and no longer marks the harness as needing attention.
- When a tool service such as PostHog turns down a sign-in, Settings › Tools now shows the service's reason instead of saying the sign-in response could not be verified.

## [0.80.4] - 2026-11-02

### Fixed

- When Noodle's own Grok Build sign-in is missing, Settings › Harness now offers to sign in instead of saying the account check stopped or timed out.

## [0.80.3] - 2026-11-01

### Fixed

- When Noodle Hub cannot show a computer, browser or noodlet live, the viewer says why instead of only "The Hub could not show this."

## [0.80.2] - 2026-11-01

### Fixed

- The Call button is disabled while a bot on a Noodle Hub can't take a call: the Hub is out of reach, or the bot is stopped, starting, failed or paused. Messages can still be sent for it to pick up later.
- The line under a name in the sidebar and in columns shows what was last said, not Noodle's own notices such as "Back on Claude Code".
- In View › Conversation, the Attachments and Long Messages headings sit directly above their choices, with a line only between the two sections.
- A bot's Backstory and an MCP connection's Instructions show a focus ring while you type in them, like the fields beside them.

## [0.80.1] - 2026-11-01

### Added

- View › Sidebar › Show Status puts what each bot says it is doing under its name, as the widgets do; without a status it shows the start of the bot's own latest reply. A group, and a bot that has never replied, shows its latest message.

### Changed

- How a conversation lays out attachments (Wrap, Vertical or Stack) and long messages (Together, Paragraphs or Chunks) is in View › Conversation. They are no longer in Settings › Conversation; your choices are kept.
- The sidebar's icon view no longer has a Needs You section. A bot waiting on you stays in its section, as in the list, and still says why under its picture.

### Fixed

- In the sidebar's icon view, a section taller than the window no longer leaves some of its bots or groups as blank space.
- In the sidebar's icon view, right-clicking a bot or group opens its own menu, not the menu of the first one in its section.

## [0.80.0] - 2026-10-31

### Added

- View › Sidebar › As Icons shows bots and groups as a grid of their pictures, each with its name and a short line: why the bot is paused, Working while it works, or else its latest message or description. Bots waiting on you, such as for Kick or sign-in, gather in a Needs You section at the top. As List keeps the rows.

### Changed

- The sidebar's options are in View › Sidebar: As List or As Icons, Show Latest Message or Show Description, and Newest First, Unread First or Unread Section. They are no longer in Settings › General; your choices are kept.

## [0.79.2] - 2026-10-28

### Added

- Harness fallback choices can include specific profiles, including several profiles of the same harness. Bots continue on the next available login when usage runs out, keep their model when switching profiles, and return to their saved login once usage resets.
- Profiles can be opted in to usage retries on their own harness. These are tried before the ordered fallback list and work even when that list is off.

## [0.79.1] - 2026-10-28

### Changed

- The toolbar button for editing a bot or group uses a plain pencil icon.
- In View › As Columns, each header follows the list toolbar's button order. Its pencil opens the bot or group editor directly.

### Fixed

- The arc around a working bot's picture in the toolbar stays centred on the picture instead of drifting off it.

## [0.79.0] - 2026-10-28

### Changed

- Bots' pictures show their status with less noise. A ready bot has no dot; a working one is circled by a turning arc; a stopped or starting one is greyed out. A bot waiting for Kick keeps its red dot.
- A group of two shows its members' pictures diagonally across its circle, larger than before, and the borders between members' pictures are thinner on small pictures.
- In View › As Columns, each column shows its own background, reaching up under the toolbar, and the window's background no longer changes with the focused column. The focused column's header is lighter and the others' darker, in place of the line under it.

### Fixed

- Clicking a conversation in the sidebar starts typing in its message field again, in View › As List as in As Columns. Tab from the sidebar now reaches the focused column's message field too.
- In View › As Columns, clicking into another column starts typing in its message field.
- In View › As Columns, Noodle no longer quits when columns close while others further along are on screen, for example on switching to a space with fewer of them.

## [0.78.2] - 2026-10-28

### Changed

- Bots read a conversation's history the newest 100 messages at a time, and ask for earlier ones when they need them.

### Fixed

- In View › As Columns, switching spaces no longer carries over a column for a conversation the new space doesn't hold. A space with none of its conversations open shows no columns, and its empty state now fits on one line.
- In View › As Columns:
  - Record Voice Message records in the focused column.
  - Choosing a conversation in the sidebar starts typing in its column again.
  - A column's header can be dragged to reorder the columns on the first press, even while another column has focus.
  - A header dropped on a conversation is no longer added to it as an attachment.
- A bot reading a conversation's history no longer has every attachment in it copied into its workspace again each time. In groups with many files this rewrote gigabytes and took a gigabyte of memory every few minutes, slowing the Mac.

## [0.78.1] - 2026-10-28

### Added

- View › As Columns shows several conversations side by side in the main window. Click a conversation in the sidebar to open it as a column; close a column with its close button. The toolbar shows the open columns' pictures to jump between them, and each space remembers its columns. View › As List returns to one conversation.

## [0.78.0] - 2026-10-28

### Changed

- The main window stays smooth while bots reply and change status. The sidebar and the open conversation no longer redraw for messages in other conversations, and switching conversations no longer rebuilds the toolbar.
- Clicking an empty part of a conversation, between or beside its messages, starts typing in its message field.
- In a narrow conversation window, messages use nearly its full width.

## [0.77.4] - 2026-10-27

### Changed

- Bots are told that a Noodle Browser tab can lose unsent work, for example when only a few pages stay loaded at once, so they keep drafts such as post text and files to attach in their workspace and finish a post before opening other tabs.
- In Settings › Bots, an archived bot's picture is shown in grayscale.

## [0.77.3] - 2026-10-27

### Changed

- Deleting a space in Edit Spaces… asks first, so one click no longer deletes it. Only the space is deleted; its bots and groups stay in All.

### Fixed

- A bot paused on a usage limit now resumes by itself once usage is back, when the limit resets or the harness reports usage left again, instead of waiting for Kick. This applies to every harness.

## [0.77.2] - 2026-10-26

### Fixed

- Signing in to Grok Build or Muse Code really no longer opens your browser by itself. Grok Build still found a way around the earlier fix. The sign-in code and Open Sign-In Page show as before.
- The checks Noodle runs on a harness by itself, such as sign-in status, model lists and login renewals, can no longer open your browser.

## [0.77.1] - 2026-10-26

### Fixed

- Renewing a Claude Code sign-in no longer shows "A keychain cannot be found to store …" over and over in the half hour before it expires. Choosing Reset To Defaults there could reset your login keychain.

## [0.77.0] - 2026-10-26

### Added

- You can sign out of a harness in Settings › Harness: click its sign-in status for Sign In Again and Sign Out, and, for Codex and Claude Code, the account it is signed in to. Signing out removes only Noodle's own sign-in for that harness; the one you use in Terminal is kept. Bots that use it pause until you sign in again. A profile's sign-in status in Profiles works the same way.

### Changed

- Where a bot chooses its profile, the Default sign-in shows the Codex or Claude Code account it is signed in to, such as "you@example.com · Default", or "Default · not signed in".

### Fixed

- Claude Code bots no longer all lose their sign-in overnight. When one bot's Claude Code gave up on a login another renewal had just replaced, Noodle passed its emptied login to every other bot, and the renewal was lost.
- Signing in to a harness or one of its profiles in Settings brings back the bots waiting on that sign-in straight away. Before, they stayed paused for up to ten minutes, and the profile kept saying "Sign-in required" meanwhile.
- A conversation whose bot waits for sign-in offers Sign In… instead of Kick, which could not help.
- Starting a harness sign-in, install or update in Settings › Harness shows its progress beside the harness's links instead of on a line of its own, so the rows below no longer jump.

## [0.76.1] - 2026-10-26

### Fixed

- The down arrow in a conversation waits until you have scrolled well above the latest message, as on iPhone, instead of showing when you are just a few lines short of it.
- Signing in to Grok Build or Muse Code no longer opens your browser by itself. Noodle shows the sign-in code with Open Sign-In Page, so you open the page when you're ready.

## [0.76.0] - 2026-10-25

### Added

- A conversation scrolled up to older messages shows a down arrow above the message field. Click it to go back to the latest message, and new ones follow again. It hides once the latest message shows.

### Changed

- Noodle keeps its own sign-in for every harness, separate from the one the harness uses in Terminal and from a Noodle Hub on the same Mac, so they no longer use up each other's sign-ins and sign each other out. After updating, sign in once in Settings › Harness. Bots with unrestricted access no longer use your own harness settings and conversations in your home folder. In a bot's settings, the sign-in it uses without a profile is called Default. The copies of the Terminal sign-ins Noodle kept for its bots are deleted, and deleting a profile now also deletes the copy of it its bots shared.
- Noodle renews a Claude Code sign-in itself half an hour before it expires and hands the renewal to its bots, so they no longer all renew at the same moment, which could leave every bot signed out.

### Fixed

- A conversation scrolled back down to its latest message by hand follows new messages again. Before, Noodle left out the part of the conversation under the titlebar, so it thought you hadn't reached the end yet. Thanks to Emircan Sahin for finding this.
- The alert that asks you to sign in again when you Kick a paused bot no longer comes back after you choose Open Harness Settings in the main window. Every button of Kick's alerts now closes it for good.
- Text selected in a table can be annotated with the Add Annotation shortcut, in a conversation and in the whole table opened from its rows, instead of beeping.
- A bot made by a Noodle version older than 0.13.0 or 0.14.0 no longer keeps every other bot from starting, or Noodle from checking for updates. Only that bot waits, marked Needs an upgrade, and its message says how to upgrade it: back up your Noodle data, install the version it names from its release page, open it and accept each update. Upgrade Steps in the message opens the [full steps](docs/releases.md#bots-from-older-versions).
- A Claude Code bot whose sign-in has stopped working now stays paused as "sign-in needed" on the Mac and on your iPhone, instead of showing as ready again after each automatic retry. Settings › Harnesses says sign-in is required and offers Sign In, though the saved login still looks valid; for a bot on a profile, so does that profile in Profiles. The bot comes back by itself within about ten minutes after you sign in again or another bot's refresh gets the login working. It also tries the same login again after 5 minutes, then twice as long after each refusal, up to every 4 hours, so a login the service turned away only for a moment doesn't leave the bot waiting for you.
- Retry Now, in the alert of a bot waiting for sign-in, now always retries. Before, it often did nothing, when Noodle had tried the bot again in the background while the alert was open.

## [0.75.0] - 2026-10-24

### Added

- More Shortcuts actions: Open Chat opens your chat with a bot or group, and Call Agent calls a bot, opening your chat with it instead when it can't take calls. Send to Agent can send files, with or without a message, copied into the conversation as dropped files are, and can open the chat after sending.
- Bots are told about Noodle Browser tabs they opened and then left unused for six hours, so they can close the ones they no longer need, as they are about computers they left running. Needs the latest Noodle Browser.

### Changed

- In a Hub's Users in Settings, admins have an Admin tag in the accent colour beside their name, and suspended people a Suspended tag in orange, instead of grey text after their plan.

### Fixed

- Clicking back into a window no longer leaves it ignoring every click until you move it. When macOS didn't bring the app forward on the first click, the next click now goes through.
- When Noodle Computer is open but stops answering, Noodle no longer keeps trying to open it, which stacked up "not responding" alerts. Bots and Settings now say it isn't answering and should be quit and opened again.

## [0.74.1] - 2026-10-23

### Fixed

- Noodle uses tens of megabytes less memory: the pictures on shared browser tab, computer and noodlet cards are read when a card is shown instead of all being kept from launch.

## [0.74.0] - 2026-10-23

### Added

- Bots can continue on another harness when theirs runs out of usage. Turn it on in Settings → Harnesses and put the harnesses in order. A bot whose harness runs out moves to the next one that is on, installed and has usage left, with that harness's default model, and says so in its conversation, such as "Codex is out of usage, continuing on Claude Code". It goes back once its own harness has usage again, at a moment it is not working, or when you choose Kick. Bot settings are not changed. If every harness is out of usage, the bot pauses as before.
- Sign in to a page in a Hub bot's browser you watch live with this Mac's own fields: click Sign In… at the top of the live view, pick your login from Passwords or type it, and click Fill. Codes from Messages are offered too. Turn on Submit to send the form as well. Needs a Hub and Noodle Browser that offer it.
- Choose how a group notifies you: Control-click it in the sidebar and choose Notifications, then Default, All Messages, Mentions Only or Muted. In Mentions Only, a reply notifies you and counts on the Dock icon only when it names you, by your full name or your first name alone, not inside code; other replies still show unread. A muted group sends no notifications, not even for your name, stays out of Unread and isn't counted on the Dock icon; its row shows a dimmed dot when there are new replies. Settings → General has "In groups, notify me for" for the groups on Default. On a Noodle Hub your name is the one the Hub lists and the choices apply to all your devices; on This Mac as a Hub it's your Mac account's full name, and the choices reach your iPhone too. One-to-one chats always notify. A Hub that can only mute groups shows Mute and Unmute instead.

### Changed

- Codex and Claude Code bots that run out of usage now pause until you choose Kick, as Grok Build bots do, instead of trying again with every message.
- Files in conversations with bots on a Noodle Hub no longer all download to this Mac. Pictures, videos and PDFs show the Hub's preview, and a file downloads when you open, share, save or drag it, or use it as a background. Downloaded files take up to 2 GB for each Hub; past that, the ones you opened least recently are removed from this Mac and download again when you open them. Files sent to bots this Mac hosts still download, as the bots read them.

### Fixed

- On mobile, tapping the padding around the message text focuses the input, including near the top and bottom of the visible field.
- Mobile conversations stay aligned as the input grows, keep their end in view as the keyboard moves, and stop following new messages immediately when you scroll up to read older ones.
- Link previews use far less memory: a page's picture is read at the size its card shows, and the full-size picture and icon are no longer kept.

## [0.73.0] - 2026-10-22

### Added

- Bots can shower a chat with pasta for a moment nobody is quite sure about: `messenger --effect pasta` drops penne, farfalle, fusilli and macaroni from the top of the conversation. Like confetti, it plays once in the conversation you have open and shows a still 🍝 under Reduce Motion.
- Put your joined Hubs in order in the Spaces menu: choose Spaces → Edit Spaces… and drag them. All and This Mac stay first. The order is kept on this Mac.
- Settings → General → Sidebar shows chooses what the line under each name in the sidebar says: Latest Message, as before, or Description, what the bot or group is for. A bot or group without a description keeps showing its latest message.
- Drag a file from a conversation onto another bot or group in the sidebar to send it there straight away, as Forward… does without a comment. The row it will go to is highlighted while you drag. Any other file dropped on a row opens that conversation with the file ready to send.
- A bot on a Noodle Hub that does not answer for now says why in its sidebar row and at the top of its conversation, such as "Paused: plan limit, resumes at 14:20" when you used the tokens your plan allows, or "Paused: recovery interrupted". Needs the Hub updated.
- Basecamp can be added as a tool.

### Changed

- While this Mac serves your devices, Noodle logs each call it rings through Noodle Push and how many devices it rang, under Calls in Console.
- A bot can call you right away when you wrote to it in the last 5 minutes, such as to ask for a call, even if it called less than 30 minutes ago or already three times today. Calls it places on its own keep those limits, and one call rings at a time.

### Fixed

- While this Mac serves your devices, a bot's call rings your iPhone through Noodle Push even right after the phone locks or Noodle goes to the background on it, instead of ringing only in an app the phone has suspended.
- Settings → Bots and Settings → Groups open straight away with dozens of bots and groups. Each bot’s picture is shrunk once for the size it is shown at instead of on every redraw, and each row is built once instead of up to four times.
- Noodle no longer grows in memory after Settings was opened once: the closed Settings window kept updating out of sight for as long as the app ran.

## [0.72.1] - 2026-10-22

### Added

- Noodle records in the Mac's system log every command a bot runs: which bot ran it, the program, when it started and ended, and its peak memory. Command lines and output are not logged; they stay in the bot's conversation. To see the last day's entries, run `log show --predicate 'category == "audit"' --last 1d` in Terminal.

## [0.72.0] - 2026-10-21

### Added

- Calls from bots on this Mac also ring your iPhone, and your other Macs, while they are joined to this Mac with Settings → Hub → Let My Devices Reach This Mac and Noodle is open on them. Answer on the iPhone to take the call there. Answering, declining or missing the call on one device stops it ringing on the others, and the conversation gets a single card.
- Calls from bots on this Mac ring your iPhone even while Noodle is closed on it or it is away from home, on the phone's call screen with the bot's name, once Noodle on the iPhone is updated. Needs Let My Devices Reach This Mac on, and for a phone away from home, a way to reach this Mac from outside.

### Fixed

- Noodle no longer grows in memory while Settings → Hub → Let My Devices Reach This Mac is on: each request from your devices kept a little memory for good, which added up over days.
- Long conversations with pictures, shared tabs and computers use far less memory: pictures scrolled out of view are let go after a few seconds and load again when you scroll back, Noodle remembers at most 64 MB of them, and shared tab and computer pictures are kept at the size they are shown.

## [0.71.0] - 2026-10-20

### Added

- Bots on this Mac whose harness takes voice calls (Codex) can call you when something needs you now. The call rings in a panel in the top right corner with the bot's reason, and Answer starts the call in its conversation. It rings as a time-sensitive notification, so Focus and Do Not Disturb decide whether you hear it, and it does not ring while you are on a call. A call you decline or miss leaves a card in the conversation, and the bot is told so it can write instead. A bot can call at most once every 30 minutes and three times a day.
- Calls from your bots on a Noodle Hub ring on this Mac too, in the same panel, and stop when you answer or decline on another device. A call you miss there shows as a missed call in its conversation here. Needs the Hub updated.
- Bots with a computer have a `terminals` tool that lists their own open terminals there, with when each was opened and last used and whether a command is running, so they can find and close ones they lost track of. Their Computer skill tells them to close terminals they no longer need. An older Noodle Computer answers "Update Noodle Computer to list your terminals."

## [0.70.0] - 2026-10-20

### Added

- Settings → Hub has Computers & Browsers… for each Noodle Hub you joined. It lists all your computers and browsers there, whichever bots have them. Edit… changes one's name and description, and Delete removes it after saying which bots lose it.
- A bot that waits for Kick says so in its sidebar row and at the top of its conversation, with the reason in a few words, such as "Paused: recovery interrupted" or "Stopped", and a Kick button beside it. Hover over the reason for the full message. If Noodle is in the background when a bot pauses, a notification says so.
- Settings → Harness shows how much of each signed-in Codex and Claude Code account's plan limits is used, such as the 5-hour and weekly limits, and when each resets, beside the harness and under each of its profiles. Codex reports its limits when Settings opens and both report them during their bots' turns; where nothing has been reported it says Not available.
- Forward… in a file's menu in a conversation sends the file to another bot or group, with an optional comment. It arrives there as your message, as if you had attached the file yourself.

### Changed

- Clicking a voice message shows its transcript in a balloon, with the waveform to play it and click or drag through it. The sentence being played is marked, roughly, since it follows the time rather than the words, and clicking a sentence plays from there. Copy copies the transcript. The play button still plays and pauses, dragging the message still exports the recording, and Show Transcript in its menu opens the same balloon.

## [0.69.1] - 2026-10-19

### Fixed

- Deleting a browser in Edit Bot no longer says it moves to the Trash. It says its sign-ins and history are erased for good.
- The widget gallery shows sample bots in every size of both desktop widgets, and placed widgets load only the bots they show, so they should no longer come up empty.
- An urgent message to a busy bot on fx, OpenCode, Grok Build or Apple Intelligence no longer cancels its work. The bot gets the message when its turn ends; asking it to stop still stops the turn.
- Remote Apple models whose saved catalog default is missing or no longer offered send no reasoning_effort instead of an empty one the provider rejects.

## [0.69.0] - 2026-10-18

### Added

- Krea can be added as a tool.

### Changed

- Bots and apps outside Noodle can no longer bring a browser's window up on your screen. Bots send a card for the tab instead, and you open it.

### Fixed

- In a patch review, dragging across lines selects them, and Add Annotation with no lines selected comments on the whole patch. Annotate Region marks a region of the review, as in other previews, and closing a comment without saving no longer stops the next one from opening.
- Comments on attachments reach bots on a Noodle Hub with what they refer to, including the comment on a marked-up picture, instead of arriving as plain files. Comments from those bots arrive here as comments too.
- A message a bot on a Noodle Hub or on This Mac as a Hub has taken shows as Delivered straight away, even when the bot does not reply.
- When the model service is too busy to answer a Codex bot, the bot tries again by itself up to three times over the next few minutes instead of leaving your message unanswered.

## [0.68.0] - 2026-10-18

### Added

- A .patch or .diff file in a conversation shows the files it changes on its card, and opens in a review: a walkthrough of its commits, every file grouped by folder with a Viewed checkbox that Noodle remembers, and comments on the lines you select, which reach the bot like any other annotation.

## [0.67.0] - 2026-10-17

### Changed

- A message you send a Claude Code bot while it is busy reaches it without cancelling the work it has running in the background; the bot decides whether to stop. A bot stuck in one long step with nothing running in the background is still interrupted to read it.

### Fixed

- This Mac as a Hub, reached through your router, comes back within minutes, not half an hour, when the router forgets the port it opened, restarts or gets a new internet address, and right away when this Mac joins another network.
- Noodle reconnects to a Hub sooner when it stops answering: a live connection silent for 25 seconds, or a request unanswered for two minutes, is dropped and tried again.
- Closed sheets and Settings windows are freed, so the app no longer slows down the longer it runs.
- A closed Usage window no longer keeps reading usage history, which slowed scrolling and typing.
- Noodle no longer quits at launch when a bot's folder cannot be read; it shows what is wrong instead. A bot folder missing its workspace or runtime folder, as a crash or a full disk can leave it, gets them back and the bot loads.
- Voice calls start with Bluetooth headphones connected instead of failing with a Core Audio error. A call that still cannot use the microphone or speakers says so in plain words, and the bot's voice keeps playing when the headphones switch modes during a call.

## [0.66.0] - 2026-10-17

### Added

- Settings › General › Sort conversations: keep the sidebar newest first, put unread bots and groups first in their section, or gather them in an Unread section below the pinned ones. Pinned bots and groups always stay on top, in the order you pinned them.

### Changed

- The sidebar orders bots and groups by their latest message; renaming or editing one no longer moves it up.
- Add Bots in a group lists the bots in the space you are viewing first.
- A bot that opens a noodlet and then leaves it unused for 15 minutes is asked to close it, as it already is for a computer it leaves running.
- Bots in several groups keep each group to what its description, or else its name, says it is for, reach people outside a group through a group they share, and stop acknowledging every message.

## [0.65.1] - 2026-10-16

### Changed

- Inline code in messages is a little smaller and dimmer, so it sits more quietly in the text.

### Fixed

- The Usage window's bot menu shows the chosen bot's name next to its picture.
- A bot waiting for sign-in comes back by itself again, and Kick's Retry Now restarts it, after the bot changed its own status.
- Bots on a Claude Code or Antigravity login pick up a login refreshed by your own Claude Code or Antigravity while they run, instead of failing with a revoked token.
- When a Claude Code bot renews its sign-in, your own Claude Code gets the renewed sign-in instead of asking you to sign in again.

## [0.65.0] - 2026-10-16

### Added

- A morning demo scenario: scheduled research, a generated cover, a shared newsletter draft and a quick game before coffee.
- A breach-response demo scenario: detection, incident response and threat research teams of agents working an active breach overnight.
- Settings > Chat > Long messages can split long replies into a bubble per paragraph, or into short chunks that keep a lead-in with its list.

### Changed

- While a noodlet loads, its last step reads "Almost ready" instead of "Opening its page".

### Fixed

- Group pictures look sharp instead of soft and muddy.
- Codex 0.163.0 and later is recognised again, so Settings > Harness shows its real version and Noodle can install it.

## [0.64.0] - 2026-10-15

### Changed

- The starter team the welcome makes wear drawn faces that suit their names, in place of icons.
- Icon editors show a Picture or Symbol switch, with only that choice's options beneath it, in place of Use Symbol Instead. Switching to Symbol and back keeps the picture until you press Done, and Create Image… reads Edit Image… when there is a picture to start from. Editing a bot's picture no longer adds its name and description to your prompt.
- The background picker offers 40 gradients in place of four, from pastels to neutrals, as a grid of round swatches. Gradients are no longer dimmed, so they show their true colours. Backgrounds chosen on your iPhone for bots on your Noodle Hub need the Hub and iPhone app updates released alongside.
- New Bot and New Group let you choose the conversation background before creating.
- The Conversation Background sheet no longer repeats the conversation name.
- The personal-assistant agenda, freelance pipeline and Almanac landing page in the demo scenarios have clearer layouts and more polished artwork.
- The Usage window's bot menu shows each bot's icon beside its name.
- The Usage chart's day breakdown stays inside the chart instead of running off the top of the window.
- Messages now fade into the wallpaper as they scroll beneath the toolbar, in place of the shaded band at the top of the window. Nothing fades while no message is beneath it.
- On voice calls, bots introduce themselves by their own name and speak from their description and backstory, instead of calling themselves Codex.

### Fixed

- Bot icons made from your own or generated pictures look smooth at small sizes instead of pixelated.

## [0.63.0] - 2026-10-14

### Added

- Bots can stop a computer assigned to them when they are done with it. This needs the Noodle Computer update released alongside.
- A bot that starts a computer and then leaves it unused is reminded to stop it: after it has run for 30 minutes with nothing using it for 15. This needs the Noodle Computer update released alongside.
- New bots get a drawn face that suits their name, and a new one with each name you try, until you choose an icon. Bot icons also offer Choose Face… to pick from all of them.

### Changed

- Voice calls use the microphone chosen for dictation in Settings → Chat, and Noodle's own call connection instead of a hidden web page, which macOS could slow down.
- Calls to a bot on your Noodle Hub send their audio over your Hub connection, and the Hub connects to the bot's voice. This needs the Hub update released alongside, and calls from your iPhone to bots on this Mac need the iPhone app update.
- Bots know their own name and description, not just their backstory.
- Bots say they are on a slow request and keep answering messages while it runs, using their harness's background tasks where it has them, instead of going quiet until it finishes.
- A new bot introduces itself as soon as it is ready, without waiting for you to write. The starter team introduces themselves in their group instead of answering a greeting sent in your name. Bots made on your Noodle Hub need the Hub update released alongside.

### Fixed

- A Codex bot whose request fails, for example after a network timeout, answers the next message instead of staying stuck until Kick.
- Opening a noodlet a bot is still testing asks whether to close the bot's test session, instead of refusing with an error. This needs the Noodle Applet update released alongside.

## [0.62.0] - 2026-10-14

### Fixed

- Clicking a bot's picture in either desktop widget opens its chat, just like clicking its name.
- Long lists in Settings → Bots and Settings → Groups show their scroll bar again.
- The welcome no longer says Not joined under Noodle Hub when this Mac has joined one.
- Links in your own messages are white and underlined instead of blue on the coloured bubble.
- Editing a bot offers only harnesses from where it runs, this Mac or its Noodle Hub. Before, choosing one from elsewhere could leave the bot unable to start.

### Added

- Edit → Paste as Attachment (⌥⌘V), also in the message field's context menu, attaches copied text as a file however short it is.

### Changed

- Settings → Companions and the Window menu list Noodle Applet first, then Computer and Browser.

## [0.61.0] - 2026-10-13

### Changed

- Apple Intelligence's on-device model is no longer offered to bots by default. Add it in Settings → Harnesses → Apple Intelligence → Local Models to use it. If your bots already use it, updating adds it for you. Noodle installs this release before any later update.
- A noodlet opened on iPhone through This Mac as a Hub no longer waits for its files to be packed before the phone knows whether it changed, so the phone can start the version it has at once.

### Added

- Desktop widgets. Bots opens a chat with a bot in one click; the small size holds your first bot. Bot Status shows your most recently active bots, which of them are working, and each bot's status or else the start of its latest reply.
- Bots keep the work you ask them to keep doing in their own assignments file, and every heartbeat does the next round of each item. Bots move such work there from their preferences the next time a heartbeat finds it.
- Organize in a bot's conversation menu asks an idle bot to tidy its own files: recurring work moves into assignments, memory is brought up to date and stale files go. The bot sends a short note on what changed. It is on iPhone too, for bots on This Mac as a Hub.
- The welcome offers Noodle Hub beside the accounts, so you can start with the harnesses a Noodle Hub lends you instead of signing in to one on this Mac.

### Fixed

- Bots no longer settle into only checking their inbox on every heartbeat after a long run of quiet ones; each heartbeat now names the work to do.
- Restricted Muse Code bots start again. Muse Code 1.4.4 and later stopped with "Agent Definition filesystem source failed".

## [0.60.0] - 2026-10-13

### Added

- Bots can set repeating wake-ups on a cron schedule, such as every weekday at nine, for work you ask them to do regularly. A repeating wake-up keeps coming back until the bot cancels it, at most once every five minutes.
- Bots get a built-in skill for keeping their preferences and memory files: a new instruction replaces the one it supersedes, checks that found nothing are not logged, and long files get compacted.

### Fixed

- On a heartbeat, a bot you asked to keep doing something, such as a daily search, does the next round in full instead of stopping after a quick look.
- Settings → Bots shows "Active now" for a bot that is working, and a turn cut short by a restart counts as activity. A bot busy after a restart could look idle for half an hour.

## [0.59.0] - 2026-10-12

### Added

- You can drop a picture from Finder or a browser onto the icon editor for a bot or your Hub picture to use it as the icon, as you already could for backgrounds.
- Bots can schedule their own wake-ups, with a note on what to do then, to come back to work they are waiting on. At most three wait at once, and a bot that has woken itself twelve times in a row waits until someone writes to it.

### Changed

- Settings → Bots shows when each bot was last active instead of when it last had a heartbeat. A busy bot rarely needs a heartbeat, so the old time made active bots look neglected.
- Edit Bot explains what a bot's backstory is for, and the Backstory and MCP Instructions boxes look like the other text fields.
- After a bot sends a message, Messenger tells it whether unread messages are still waiting, or asks it to finish anything it left open, so bots follow up instead of stopping after one reply.
- Bots no longer see website forms marked up as WebMCP tools; they fill such forms like any other. Only tools a site registers in JavaScript are offered.

### Fixed

- Clicking into a window from another app with the trackpad no longer leaves the window ignoring clicks for a while. The sidebar, buttons and everything else could stop responding until macOS gave up waiting for the first click to finish.

## [0.58.0] - 2026-10-12

### Added

- Inkbox can be added as a tool.

### Fixed

- Wrapped text in message tables no longer overlaps adjacent rows.
- Table header backgrounds stay within the header when its height changes.
- Previewing a web link no longer crashes Noodle when the page submits a form or reloads. Quick Look asked whether to open it and could close while asking; the preview now just stays on the page.
- A Codex bot on a voice call can save files and run its tools again. Once Codex had restarted, every command it tried during a call was blocked.
- A sheet such as Edit Bot can no longer get stuck on screen after the window it belonged to has gone. Its Cancel and Save did nothing and only quitting Noodle removed it; such a sheet now closes on its own.
- The bars while you record a voice message scroll at a steady speed instead of slowing down and speeding up.

## [0.57.0] - 2026-10-12

### Changed

- The chosen effort in Edit Bot is shown at the same size as its Effort label.
- Edit Bot's Computers and Browsers tabs look the same when you have none yet: **Add** opens the list, which has **New** and **Open App**.

### Fixed

- Settings and sheets no longer bounce when you scroll them while everything already fits; only content taller than the window scrolls.
- A bot no longer stops partway through its work when the Mac runs low on memory. macOS was closing the helper that runs bots, which ended the bot's current reply.
- The scrollbar in a voice call's transcript popover stays clear of its rounded corners.

## [0.56.1] - 2026-10-11

### Fixed

- **Choose Harnesses** turns harnesses on and off again when you press Done; the choices were being dropped.
- A conversation's scrollbar starts below the toolbar shade instead of fading out under it.

## [0.56.0] - 2026-10-11

### Added

- Kling can be added as a tool.
- Image Generation, a built-in tool that makes pictures on this Mac, from a description or by reworking a picture. Download Stable Diffusion XL models in Settings > Tools, pick the default, and add the tool to any bot. Bots kept on a Noodle Hub can use the Hub's image models too.
- Remote Models: TensorFold, for the models a TensorFold server on this Mac serves, with the context it serves each one with. The API key is optional.

### Fixed

- The scrollbar in the Shared menu of a conversation's toolbar stays clear of the menu's rounded corners instead of looking cut off.
- Noodle no longer holds up its window while your phone loads conversations from it, and no longer re-reads every attachment each time.
- Opening Settings or a bot's sheet no longer reads every installed harness in full again to check its signature; a harness is checked again once it changes.
- Scrolling a conversation with pictures stays smoother: previews are made at the size they are shown and kept in Noodle's cache folder, so scrolling back to one no longer decodes the original again.

### Changed

- Remote Models: picking a model a Custom server lists, such as vLLM or TensorFold, in Add Model fills in its context and output limits from the context the server reports, instead of you typing them in.

## [0.55.0] - 2026-10-10

### Changed

- Sheets that change size hide their content while they resize, animate to the new size and fade the content back in, as Settings does, and never grow taller than the screen; taller content scrolls, with the scrollbar clear of the rounded corners.
- Noodlet games can put Shift, Control and Alt on controller buttons, and let a button press a key the stick also uses, such as gas on a trigger while the stick steers.
- A noodlet the Hub is preparing says "Packing files" while it loads.

### Fixed

- A noodlet downloading from the Hub carries on from where it stopped after a dropped connection, instead of failing.
- Noodle no longer reads every conversation from disk several times a second, and checks what changed for its own devices without holding up the window, so it stays quieter while idle and while a chat is open.
- A chat effect plays even when another conversation cannot be read.
- A bot that stopped because its harness needed signing in comes back by itself once the harness is signed in again, keeping its session, instead of waiting for Kick.
- Sound in noodlets that play it through an audio worklet, as many web games do, now plays instead of failing to start.
- Edit Bot saves again for a bot that has a browser or computer that Noodle Browser or Computer no longer lists. Before, Save did nothing and the sheet stayed open.
- Error messages stay on screen until OK, including over Edit Bot and other sheets. Before, most closed before they could be seen.

## [0.54.0] - 2026-10-10

### Changed

- Switching tabs in Settings hides the old tab while the window resizes, then fades in the new one once the window has its size, as in Safari.
- The sidebar shows dates from this year without the year, such as 25 Sep. Older dates still show it.
- Bots know that noodlets made from game engine exports that run on several threads need macOS 27 or iOS 27, and prefer single-threaded exports for noodlets that must run everywhere.

### Fixed

- **Choose Harnesses** applies its choices when it closes, so the Settings window no longer resizes and moves it while harnesses are turned on and off.
- **Update Instructions** in Settings → Harness opens in a popover with the command to copy, instead of expanding the row and resizing the Settings window.
- Noodle no longer reads every bot from disk several times a second while connected to a Noodle Hub or serving as one, which kept the app busy while idle.

## [0.53.0] - 2026-10-09

### Added

- On a Mac joined to a Noodle Hub, a noodlet run on the Mac says what is happening while it comes from the Hub: Preparing on Hub, then how much has downloaded, Unpacking and Starting, and fades into the noodlet once it has drawn.
- Bots can make noodlets from a game engine's standard web export, such as Godot, Unity or Emscripten, including ones that run on several threads, in Noodle Applet, in Hub windows and on iPhone and iPad.
- **Settings → Harness → Choose Harnesses…** turns harnesses on and off. A harness that is off is left out of Settings and every harness list, and its bots do not start. New installs start with Codex, Claude Code, Muse Code and Grok Build; Macs that already ran Noodle keep every harness on.

### Changed

- Noodlets can download up to 1 GiB from the web in one request, up from 16 MiB.
- Talking to a Noodle Hub is quicker: the app keeps one connection open and sends everything over it, instead of connecting again for every request. Live views keep a connection of their own.
- The Sharing sheet in Edit Bot no longer shows a line saying who can talk to the bot.
- Bots can no longer share a noodlet that has no preview; they are told to present it first, so its card shows a picture instead of a plain icon.
- Remote Models: Custom sits apart from the named providers in the Add Account menu.
- In the sidebar menu, Pin and Spaces sit in their own group below Float on Top.
- Spaces > Edit Spaces… puts your spaces in any order by dragging, renames them and deletes them, replacing Rename Space… and Delete Space. The order follows you to your other devices and sets the ⌘ shortcuts.

### Fixed

- Opening a large noodlet from a Noodle Hub on a phone or another Mac no longer fails when the Hub takes longer than 30 seconds to prepare it.
- Changes made just as the app connects to a Noodle Hub, such as a conversation pinned on another device, are no longer missed.
- Bots no longer miss new messages because their app never showed them how to read Messenger: each wake-up now points them at the Messenger guide. Thanks to Brad Hallett for finding this.
- In a narrow window, a bot's picture beside a link card no longer slides out to the window's edge.

## [0.52.0] - 2026-10-08

### Changed

- The bot tool picker now has a **New** button like Computers and Browsers, replacing New Tool….
- Games bots make can read game controllers directly on iPhone and iPad too, with analog sticks and one controller per player.
- Games bots make keep themselves smooth on phones and TVs, lowering their resolution while they run slowly.
- New Bot, Edit Bot, New Group, Group Info, profile and model windows now change size at once as their contents change, instead of animating.
- Edit Bot shows Sharing as a row under Conversation Background and Folders; the people to share with are picked in its own sheet.

## [0.51.0] - 2026-10-08

### Added

- A noodlet from a Noodle Hub, run on this Mac or watched live, says in its top right corner when it is still starting or too busy to respond.
- Play on your phone shows every game this Mac's bots shared under Games, including ones never opened on the phone.
- When your devices use this Mac as a Hub, they can share this Mac's bots with people on the Noodle Hubs it joined, as Edit Bot does here.
- Reactions now travel both ways with people a bot on this Mac is shared with through a Noodle Hub: theirs reach the bot, and the bot's reach them.
- Chat effects from bots kept on a Noodle Hub now play here, and those from bots on this Mac reach the people they are shared with.

### Changed

- The Add Browsers and Add Computers lists in Edit Bot now end with short New and Open App buttons with icons, instead of long names that were cut off.
- A chat effect a bot sends now waits until you open its conversation, for up to a day, instead of being dropped when you are not looking. It plays once, on whichever of your devices shows the conversation first.
- The New Group and Group Info windows now resize smoothly as their contents change, like New Bot and Edit Bot.

### Fixed

- Noodlets bots share now show their preview instead of a plain icon: bots are told to present a noodlet rather than just attach it, and a bot that attaches one with no preview is told to present it.
- When a Codex bot's model service rejects a request, Needs Attention shows the service's message instead of its raw response.
- Restricted Codex bots can use custom models from your Codex settings. They now get your chosen model provider, custom providers and model catalogue, where before every message failed.
- Kick now restarts a Claude Code or Codex bot after you sign in again. Before, it showed "Could not prepare recovery" and every later Kick did nothing.
- An OpenCode bot's model list in Edit Bot now includes the custom providers in its own `opencode.json`, and a model missing from that list shows its name instead of the harness default.

## [0.50.0] - 2026-10-07

### Added

- Bots on this Mac can be shared with people on any Noodle Hub you joined, in Edit Bot under Sharing. They talk to the bot on the Hub in conversations of their own, while it runs here with its folders, tools and sign-ins. It shows online to them while this Mac is connected, and answers what they wrote meanwhile once it is back.
- Typing @ also offers the people a conversation's bots are shared with on a Noodle Hub, below the bots, so you can ask a bot to write to them.
- Make your own spaces with any bots and groups, from this Mac and any joined Noodle Hub. Choose Spaces → New Space, or New Space in a conversation's Spaces menu, which also adds that conversation. Each space keeps its own pins, and new bots and groups made in a space join it. Your spaces are the same on your Mac, iPhone and iPad through iCloud; this Mac picks up changes from your other devices whenever you switch to Noodle.
- Once you have joined a Noodle Hub, the Spaces menu also has This Mac, right after All on ⌘2, with only the bots and groups kept on this Mac and the same pins as All. The Hubs now start at ⌘3.
- A games guide in the documentation explains how to have bots make games and how to play them on a Mac, iPhone, iPad or TV, with game controllers, and together with other people through a Noodle Hub.

### Fixed

- Restricted bots can no longer connect to other programs on the Mac through local sockets, such as ssh-agent, Docker or other apps' helpers. Internet access and the bot's own workspace are unchanged.

## [0.49.0] - 2026-10-07

### Added

- Coinbase can be added as a tool.
- Bots that take voice calls have a Call button on their profile card, which starts the call and opens your conversation with them. With more than four actions, the card puts them on two rows instead of growing wider.
- The Spaces menu shows All, or only the bots and groups of one joined Noodle Hub. Press ⌘1 for All and ⌘2 onwards for each Hub. Pins in a Hub's space are kept on the Hub, so they are the same on all your devices, in the order they were pinned; pins in All stay on this Mac, and are shared with your devices joined to it through Settings → Hub.
- In a Hub's space, New Bot starts on a harness that Hub lends and New Group starts on that Hub, so they show in the space. You can still choose another.
- Press ⇧⌘C to call the bot in the current chat, or to end the call in progress. You can change the shortcut in Settings → Keybindings, like the one for voice messages.
- In Choose Conversation, press ⇧⌘C instead of Return to open the selected conversation and call its bot, or ⇧⌘D to open it and start a voice message.

## [0.48.0] - 2026-10-06

### Added

- Right-click a bot in the sidebar and choose Show Usage to open the Usage window filtered to that bot.
- AgentMail, Airtable, Amplitude, Apify, Asana, Atlassian, Axiom, Cal.com, Calendly, Circleback, ClickHouse, Close, Cloudinary, Contentful, Convex, Coupler.io, Datadog, Dropbox, ElevenLabs, fal, Fathom, Gamma, Grafana, Guru, Harmonic, Hex, Honeycomb, Intercom, Lucid, Mem, Mercury, Mermaid Chart, Mixpanel, MotherDuck, Otter, PostHog, Postman, Railway, Read AI, Readwise, Semgrep, Socket, Sourcegraph, Square, Tavily, tl;dv, Upstash, Whimsical and WordPress.com can be added as tools.
- Tables in messages appear as tables in their own bubble, between the text around them. Click a column header to sort it. Long tables show their first rows, with a button to see the rest, and the hover or right-click menu copies or saves a table as CSV. Notifications and the sidebar leave tables out.
- Help > Connect asks whether you want to use this Mac from your other devices, which opens Settings > Hub, or share your harnesses with other people, which points you to Noodle Hub and its download.

### Fixed

- Settings > Hub > Name shows the current name, ready to edit, and says to press Return while a change is unsaved.
- Ending a voice call releases microphones that finish starting afterwards, Mute chosen while connecting stays on, and playback failures are reported instead of leaving a silent call running.
- Comments on a web page previewed from a link now save when the page is on this Mac or your local network, or its address has capital letters, instead of failing with "The selected attachment could not be imported."
- Claude Code bots that hand work to background agents now show as working until that work finishes, and the follow-up they post afterwards appears in the activity log, instead of showing "Claude Code ready" while they are still busy.

## [0.47.0] - 2026-10-05

### Added

- You can call a Codex bot that runs on this Mac: click the phone button in its conversation's toolbar and talk things through. The bot answers aloud and works on what you ask. The toolbar shows the call's time, Mute and End Call, so you can keep typing and sharing files while you talk, and the call hears about them too. What is said appears in the conversation as compact transcript blocks, split by anything typed or shared during the call so everything stays in order. Each bot has its own voice, chosen on the Harness tab when you create or edit it, with a sample of each to listen to; until you choose, Noodle picks one that suits its name. Calls use the bot's Codex sign-in, so your voice is sent to OpenAI.
- Codex bots you keep on a Noodle Hub, and ones shared with you there, take calls too, from Noodle and from Noodle for iPhone. The Hub runs the bot and keeps the call in the conversation; your voice goes straight to OpenAI, not through the Hub. A Hub bot's voice is chosen in its editor, as for bots on this Mac.

### Changed

- Hub live views, Hub noodlets and the screen capture picker no longer show an Annotate button; annotate with the Annotate Region shortcut.

### Fixed

- Run on Hub and Run on This Mac in a Hub noodlet's panel sit on the header line again instead of being cut off below it.

## [0.46.0] - 2026-10-05

### Added

- This Mac can be given a name of its own for your devices in Settings > Hub > Name, so it is not known by the Mac's name. Your devices pick up the new name within a minute. Clearing the name goes back to the Mac's.
- When a bot's harness needs you to sign in again, Noodle shows a notification once, even while it is in front. Clicking it opens Settings > Harness.
- You can choose your picture on a Noodle Hub with Your Picture… under it in Settings > Hub: take a photo with the Mac's camera, choose one, or pick a symbol or your initials on a colour. Everyone on the Hub sees it, and Sharing in a bot's editor and the Hub's Users show each person's picture.
- A privacy guide in the documentation explains what model providers see, the training risk of personal subscriptions, and how to keep work on your Mac or with a provider that does not train on it.

### Changed

- Sharing in a bot's editor shows everyone on the Hub as pictures to click, right in the editor rather than in a separate sheet, with a line saying who can talk to the bot.

### Fixed

- A bot waiting for you to sign in, for usage to return or for a Kick after a safety stop no longer restarts its harness every 30 seconds. Claude Code and Antigravity bots did this after their sign-in expired.
- Scrolling quickly through a conversation with many links no longer freezes Noodle for seconds at a time: a link's preview is fetched once it stays in view, not for every message scrolled past.
- Link previews keep their picture at the size the card shows it rather than the web page's full-size image, so conversations with many links use less memory and disk.
- Your bots kept on a Noodle Hub no longer offer Show Activity or Show Workspace in Finder, which opened an empty window and a folder on this Mac; they run on the Hub.

## [0.45.0] - 2026-10-04

### Added

- Apple Intelligence bots can use any server with an OpenAI-compatible API: choose Add Account > Custom in Settings > Harness > Apple Intelligence > Remote Models and enter its address and, if it needs one, an API key. Add Model describes each model: its ID, which can be picked from the ones the server lists, its context and output limits, whether it accepts images and which reasoning levels it supports. Only the models added are offered to bots.
- Bots kept on a Noodle Hub can be shared with other people on it: Sharing, below the background in Edit Bot, picks who. Each person talks with the bot in a conversation of their own, and the bot knows them by name. A bot someone shared with you is for talking with only: it has no Edit Bot, Archive, Show Activity or Usage, is not listed in Settings > Bots, and is not offered for groups.
- Admins of a Noodle Hub can manage its users from Settings > Hub: Users next to the Hub lists everyone with their devices, adds people, renames them, changes their plan and whether they can pair devices, invites and removes their devices, and removes them. Admins are listed but changed only on the Hub.

### Changed

- Leave beside a Noodle Hub in Settings > Hub also removes this Mac from the Hub's devices. The Hub is gone from Noodle at once; if it cannot be reached, Noodle tells it the next time it can.

## [0.44.0] - 2026-10-03

### Added

- Apple Intelligence bots can use Ollama on this Mac: choose Add Account > Ollama in Settings > Harness > Apple Intelligence > Remote Models. No API key is needed; the account offers the downloaded models that can use tools, and Refresh Models picks up new ones.

## [0.43.0] - 2026-10-03

### Added

- Game controllers play noodlets on this Mac, as on Noodle Mobile: a connected controller presses the keys a noodlet declares for its controls, whether it runs on this Mac or is watched live from a Noodle Hub. It plays the panel in front, and nothing is drawn on the screen.

## [0.42.0] - 2026-10-03

### Added

- Groups on this Mac can share folders with their bots: choose Folders in New Group or Group Info. Each bot can use them in all its conversations, and its instructions name the group they come from. A folder shared as Read & Write anywhere is Read & Write for the bot.

### Changed

- A bot's folders moved from the Harness tab to a Folders row above Conversation Background in New Bot and Edit Bot.
- Backgrounds of conversations on a Noodle Hub are kept on the Hub, so one chosen on this Mac, another Mac or Noodle Mobile shows on all of them. This Mac shows the Hub's backgrounds in place of any it had for those conversations. When this Mac serves as a Hub, Noodle Mobile shows and changes its conversations' backgrounds.

### Fixed

- Settings > Groups scrolls a long list of groups, as Settings > Bots does, instead of growing past the screen.

## [0.41.0] - 2026-10-03

### Added

- Archive a bot or group from its sidebar menu: it keeps everything but stops running and leaves the sidebar, and an archived bot leaves its groups' pictures and messages. Bring it back with the Archived switch in Settings > Bots or the new Settings > Groups tab.
- A group's picture, in Settings > Groups or at the top of its conversation, opens its profile, as a bot's does.
- Bots and groups on a Noodle Hub can be archived from the sidebar too, for all your devices, and those archived from another device are archived here. Bring them back with Archived beside the Hub in Settings > Hub. Noodle Mobile can archive and unarchive this Mac's bots and groups when the Mac serves as a Hub.
- Apple Intelligence bots can use remote models with your own API key: add accounts in Settings > Harness > Apple Intelligence > Remote Models, several per provider if you like, and pick the models you want from each account's Models menu; the account shows only the models you picked. OpenAI offers GPT-6 Astra, GPT-6.1 Sol, GPT-6 Luna and GPT-5.6 Terra; OpenRouter and Vercel AI Gateway offer GLM-5.3, GLM-5.3 Flash, DeepSeek V4 Pro, DeepSeek V4.1 Flash, Qwen3.8 Max Prime and Qwen3.8 Flash, each with its reasoning effort. They need macOS 27 but not Apple Intelligence.
- Live views and noodlets from a Noodle Hub can be annotated: choose Annotate… in the panel's header or press the Annotate Region shortcut, mark a region and add a comment, and it goes into that conversation's message.
- A noodlet opened from a conversation can be annotated in place: in its Noodle Applet window, press the Annotate Region shortcut to mark a region over it, or the Add Annotation shortcut to quote the text selected in it, then add a comment. It goes into that conversation's message, and Applet is back in front. Needs the matching Noodle Applet.

### Changed

- New Group shows where to keep the group as a tile for This Mac and each joined Hub, instead of a menu.
- Settings has one Bots tab in place of Heartbeat and Sandbox: each bot's row has its Heartbeat, Unrestricted and Apps switches.
- Local and remote models show where they run as a tag beside their name, such as MLX or the account's name, instead of in the name.
- Bots use Noodle Applet through an applet tool, like computers and browsers, instead of their own `noodlet` command. Noodle no longer ships the command, and updating removes it, its skill and its mailbox from every bot's workspace. A bot reaches a noodlet someone shared with `--link` and the conversation. Update Noodle 0.41.0 before any later version, so the old command is cleaned up.
- A tool call made for a conversation, such as sharing a computer, keeps its result from a bot that left the conversation while it ran.

### Fixed

- The welcome's wordmark moves up smoothly, without a jump partway through.
- Muse Code bots in the macOS sandbox start conversations again. Muse Code 1.4.2-R4684.1 stopped with "deletion registry authority is unavailable".
- Settings > Harness no longer offers to install Apple Intelligence, which comes with Noodle.
- Noodlets from a Noodle Hub open again.

## [0.40.0] - 2026-10-02

### Changed

- Setting up a first bot offers only Codex by OpenAI, Claude by Anthropic, Muse by Meta and Grok by xAI, centred on a plain background; the other harnesses are set up in Settings. The welcome moves on to them by itself once the wordmark is written. Choosing one downloads what it needs and opens sign-in by itself, with no Continue, Install or Sign In click in between, and Back returns to the accounts. Once you are signed in, Noodle makes a team on that account, a personal assistant, a full-stack developer and a researcher, and introduces them; Continue opens their Team group and sends them a welcome to answer, instead of asking for a bot's name.
- Help > Set Up a Bot… is now Help > Welcome and plays the welcome from the start. Once you have bots, it only sets up the account you choose and returns you to your conversations. The empty window's Set Up Your First Bot opens the welcome too, instead of a sheet.
- Noodle's window opens in the middle of the screen the first time; after that it opens where you left it.
- Closing the window during the welcome asks first; leaving counts as Not Now.
- Harnesses are listed in the welcome's order everywhere, including Settings > Harness: Codex, Claude Code, Muse Code and Grok Build, then FX and OpenCode, with Antigravity and Apple Intelligence last.
- A harness's manual installation steps keep Open Terminal, Installation Guide and Check Installation on one line.
- Bots that run on a Hub no longer offer folders from this Mac, which they could never use.
- Settings > Hub tags Tailscale addresses as tailscale, lowercase like home and internet.
- Long conversations open on their latest 100 messages and show earlier ones as you scroll up, so new replies no longer slow down as a conversation grows.
- Create Image… in a bot's Bot Icon starts from an avatar portrait with the bot's name and description, instead of an empty Image Playground.
- Create Image… for a conversation background makes an image the shape of the screen instead of a square.
- Edit Bot, Group Info and a floating conversation's menu show a More icon (…) instead of a settings-like sliders icon.

### Fixed

- Cancelling a sign-in while setting up a first bot, or a sign-in check that failed, no longer leaves the account on Checking… with Continue disabled.
- Checking a ChatGPT sign-in on a Mac that has never run Codex no longer fails with "The harness stopped before setup completed."
- Noodle opens its window at launch even when it was closed when you last quit, instead of showing only its Dock icon until clicked.

## [0.39.0] - 2026-10-01

### Added

- The Window menu opens Noodle Browser, Noodle Computer and Noodle Applet; those not installed are dimmed.
- Settings > Hub tags each address of This Mac as home, Tailscale or internet, and Open Port on Router says where the router opened the port or why it did not.

### Changed

- A new computer or browser made from a bot's settings is named for the bot, such as Chloe’s Computer, instead of Browser or the computer's kind.
- Settings > Hub says which ways reach This Mac from anywhere, Tailscale, the internet or your own address, and no longer says "on this network" for a Mac that Tailscale reaches.
- Retire upgrade steps for data from before the 0.28.0 milestone: harness login stamps from earlier versions, the old bot inbox location, the access settings kept before per-bot grants, and MCP skill names ending in a connection ID. Updates already pass through 0.28.0.
- A web link a bot attaches shows the page's picture, title and site, like a link in a message, instead of a .webloc file.
- A noodlet from a Noodle Hub asks once on this Mac before it uses the camera, microphone or devices on your local network, such as a TV, and Settings > Permissions lists what each was allowed, with Remove. Any noodlet reaches the internet without asking.

### Fixed

- Signing in to Antigravity or OpenCode, or to one of their profiles, shows the Terminal command in the same copyable box as harness updates, with Open Terminal and Check Again, instead of a red error.
- This Mac as a Hub closes a device's live view or update stream that sends more than the Hub reads, instead of keeping all of it in memory.
- A noodlet a device opens or watches live from This Mac as a Hub is checked by Noodle Applet too as the sharing bot's own, as it reads its files, data and secrets.

## [0.38.0] - 2026-10-01

### Added

- A noodlet a bot on a Noodle Hub shared runs on this Mac instead of streaming from the Hub. Run on Hub in its panel switches to watching it live, and Noodle remembers the choice for each noodlet; right-click its card to choose before it opens. One that uses the camera, microphone or screen always runs on this Mac, and one made as an app fits its panel without scrolling or zooming. Its data and secrets are kept on the Hub.
- This Mac as a Hub lets your phone run your bots' noodlets itself.

### Fixed

- Noodle reaches Noodle Computer, Noodle Browser and Noodle Applet on a Mac account with a long user name, instead of failing because the connection path is too long.
- A noodlet running on this Mac can lock the pointer, as a game that turns with the mouse does, instead of leaving the Mac's pointer free beside its own. Escape releases it.

## [0.37.0] - 2026-09-30

### Added

- Right-click a file in a conversation and choose Save… to save a copy anywhere, including iCloud Drive.
- A bot's profile has Computer and Browser buttons that open its assigned computers and browsers, with a choice when it has more than one.

### Changed

- Link previews are kept on this Mac for a week, so they show at once after a relaunch, and are fetched again after that.
- Stack overlaps only files Quick Look pages through together; noodlets, browsers, computers, voice messages and annotations sit side by side above them.
- Hold ⌘, ⌥ or ⇧ while clicking a web link or a file to skip Quick Look: links open in your browser, files in their default app.

### Fixed

- Bots no longer lose their computers, browsers or tools when a phone or another Mac reaches This Mac as a Hub while the Mac is locked.

### Removed

- The Link preview timeout setting. Previews wait up to 10 seconds, as they did by default.
- Bots no longer write noodlets in Swift, and Noodle Applet no longer needs Apple's developer tools. Update Noodle Applet as well.

## [0.36.0] - 2026-09-30

### Changed

- The lists for adding tools, computers, browsers and group members, and the calendar and reminders choices, no longer have a Done button; click outside to close them.
- A live view that falls behind on a slow connection picks up again from a small picture built on what it already shows, instead of a full new picture that is about 40 times larger and blurry for its first moments.
- Live views start live on a slow connection: the first picture comes at a moderate rate and more follows as soon as the device confirms it can take it, instead of the first seconds arriving late.
- Brief wobbles on Wi-Fi no longer make live video lighter than the connection allows.
- A live view on a congested connection asks for one fresh picture and waits for room, instead of asking again after every picture it could not use.

### Fixed

- Add Annotation (⇧⌘A) and Annotate Region (⇧⌘R) work in a conversation again after the main window has been closed and reopened.
- Live views are sent at the size of their window. The window's size could go unsaid when it appeared before its connection opened, so video came larger than it needed to be.
- The Shared list shows every noodlet's picture and name instead of "Noodlet unavailable" for all but the first few. Noodle now asks Noodle Applet for them a couple at a time.

## [0.35.0] - 2026-09-29

### Changed

- Live views of a Noodle Hub's browser, computer or noodlet ask for a fresh picture whenever they cannot show the next one. Newer Noodle Browser, Computer and Applet send one only when asked, which keeps video from stuttering every two seconds on a slow connection.
- Live views stay live on a slow connection. They tell the Hub which pictures have arrived, so it sends less as soon as pictures start arriving late, instead of letting them pile up in the network and show a second or more behind. When this Mac is your Hub, it does the same for your other devices.

### Fixed

- The lists for adding computers, browsers, tools and group members show names in normal text colours instead of a blue tint.

## [0.34.0] - 2026-09-29

### Added

- Settings > Companion Apps lists Noodle Mobile, with a link to join its TestFlight beta.
- Klaviyo and Evernote can be added as tools.
- Games your bots make can show a controller on iPhone and iPad instead of the keyboard, when the game says which keys it uses.

### Changed

- Automatic message delivery reaches a busy bot straight away when you say stop, wait, hold on or similar, even on Macs without Apple Intelligence. It also sends answers to the bot's questions and objections to what it is doing, and when you send several messages at once, one urgent message is enough.

### Fixed

- Reactions to a message with files show on its text, where you reacted, instead of on the files.
- Reaching a Noodle Hub no longer sometimes waits 10 seconds and fails with "The Hub did not answer in time" when a Hub has recently started or stopped on the same Mac.

## [0.33.0] - 2026-09-29

### Added

- Bots can set a one-line status with Messenger, such as what they are busy with. It shows in the bot's profile, and over the bot's circle when pinned in Noodle for iPhone.

## [0.32.0] - 2026-09-29

### Added

- Kick and New Session work from Noodle on iPhone and iPad for the bots on this Mac, as they do in the sidebar, with the same questions first.
- When this Mac serves your devices (Settings > Hub), your phone can create, edit, delete and assign the Mac's own tools, computers and browsers, and sign tools in. Changes show up in Noodle on the Mac, and bots use them straight away.
- Noodle for iPhone lists the tool services this Mac offers as a Hub when adding a tool, as the Mac's New Tool does.
- Noodle for iPhone can set a bot's reasoning effort on this Mac, from the efforts its model offers.
- Groups can be kept on a Noodle Hub you joined. New Group asks where to keep the group once you have joined a Hub, and offers only bots from that place, so a group never mixes this Mac's bots with a Hub's.
- Web links previewed in Quick Look can be annotated like attachments, with ⌘⇧A for selected text or ⌘⇧R for a region. Saving adds the annotation to your draft, with the link it refers to.
- ⌘-click a web link or its preview card to open it straight in your browser while Preview web links is on.
- Bot replies play a sound while Noodle is in front too, as in Messages. Choose the sound, or None, with Message received sound in Settings > Chat; notifications use the same sound.

### Changed

- The website writes the Noodle wordmark on as the apps do, with the swirl that rises from the bottom of the window into the word.
- Local Models scrolls its list of models once it is long, instead of growing taller than the screen.

### Fixed

- Noodle Hub is tried again for a few seconds when it is starting up or the network is settling, instead of failing at once.
- A phone paired with this Mac is offered the same harnesses, profiles and models as the Mac's bot editor. It was offered only the bot's current harness and model.
- A bot edited on a phone paired with this Mac restarts with its new harness, profile, model and effort, as after Edit Bot on the Mac. It kept running with its old settings.
- A reply that arrives while the Noodle window is closed reads the right way up when the window is opened again. It appeared upside down until you switched to another conversation and back.
- Noodle Computer stays in the background when Noodle starts it for your bots, instead of showing its window. Update Noodle Computer as well.

## [0.31.0] - 2026-09-28

### Added

- Local Models offers Qwen3.5 9B, gpt-oss 20B, Qwen3.8 27B, Qwen3.6 35B-A3B and Qwen3 Coder Next for Macs with 16 GB to 64 GB of memory, and Import Model accepts Qwen3.5, Qwen3-Next and gpt-oss models. Qwen3.5 models are used for text only.
- Sign FX in to more than one account. Profiles under FX in Settings > Harness adds a profile that signs in with Vercel, and Edit Bot > Harness chooses which one a bot uses. Each profile keeps its login in Noodle's storage, apart from the one in your home folder.
- Sign OpenCode in to more than one account. Profiles under OpenCode in Settings > Harness adds a profile, and Sign In gives the Terminal command that signs in to it. Each profile keeps its own login, settings and conversations, apart from the ones in your home folder.
- Apple Intelligence bots can change part of a file without rewriting it, write long files in parts, see the end of long command output where errors usually are, and look at images in their workspace.
- New Session, in a bot's sidebar menu and beside Kick in Settings > Harness, starts the bot with a fresh context. Its workspace, memory and messages are kept.
- Idle bots start a new session once a day by default. Settings > Conversation chooses how old a session can get (daily, every 3 days, weekly or never) and how long a bot must be idle first. Heartbeats do not count as activity.

### Changed

- The app icon uses Apple's system blue, the same flat blue as the other Noodle apps.
- The website's buttons, links and icon use the same system blue as the apps, in light and dark appearance.
- Apple Intelligence bots now work like Codex and Claude bots: they follow the bot's instructions and skills, and read and answer their messages themselves. The on-device model's small context can keep it from getting through longer tasks; local models have more room.
- An Apple Intelligence bot that uses up its tool calls in a turn now reports what it got done instead of failing the turn.
- Apple Intelligence bots with local models read files in larger pages.
- When the model's safeguards stop a response, the bot now stops after that turn and waits instead of carrying on in the same session. Kick offers Resume or New Session. Bots are also told not to note these stops in their memory or preferences as reasons to avoid a task.

## [0.30.0] - 2026-09-28

### Added

- Creating or editing a bot on a Noodle Hub lets you choose its model from those your plan allows.
- When this Mac is on Tailscale, its Hub lists its Tailscale name among its addresses, so your devices can reach it wherever they are on your tailnet.
- When this Mac is your Hub, Noodle for iPhone can pair more of your devices with it.
- When this Mac is your Hub, Largest File in Settings > Hub sets the biggest file your devices can send to it, 100 MB unless you change it.
- Web links in conversations open in Quick Look, with its button to continue in your browser. Turn off Preview web links in Settings > Conversation to open them straight in your browser.

### Changed

- Noodle follows the system's light or dark appearance instead of always being dark. A conversation with a wallpaper keeps its window dark.
- The remote address you added in Settings > Hub has an x beside it to remove it, and Add Remote Address… shows only while there is none.
- Menu and button labels follow the macOS ellipsis rule: Remove and Delete no longer end in one since they only ask to confirm, and Edit Bot in the sidebar and Edit in Settings > Tools and local models now do, since they open an editor.
- Check for Updates, in the app menu and Settings > Update, no longer ends in an ellipsis.
- Bots can no longer pop a noodlet window up on your screen. Their noodlets run out of sight until you open one yourself.
- The Usage window keeps its bot, group, measure and period choices in the toolbar, with the period's dates under the title, totals in one strip above the chart and the breakdown in a table below it.
- Buttons that only open System Settings or a web page no longer end in “…”; “…” is kept for commands that ask for something before they act.
- Install in Settings > Companions, and Get Noodle Computer, download the companion's latest installer instead of opening its project page.
- Noodlets your bots make stay in their own folders, and Noodle Applet runs them there instead of keeping a copy. Update Noodle Applet along with Noodle.

### Fixed

- When this Mac is your Hub, a file that stops arriving partway from one of your devices no longer leaves its pieces taking space. They are deleted after an hour.
- Settings > Hub updates this Mac's addresses when its network changes, such as when Tailscale connects, instead of showing the ones it found when the window opened.
- Scan with Camera, when joining a Noodle Hub, reads the invitation's QR code instead of making Noodle quit unexpectedly.

### Security

- A Noodle Hub can no longer make this Mac open a page, app or link on its own. Noodle opens a sign-in page from a Hub only for a sign-in you started, and only if it is a web page.
- Joining a Noodle Hub shows its key once the invitation is entered, and each joined Hub in Settings > Hub shows its key. Add a Device, when this Mac is your Hub, shows the same key, so you can check you are joining the right one.

## [0.29.1] - 2026-09-27

### Changed

- When this Mac is your Hub, what happens to your phone's notifications goes to the system log, under the category Notifications, with any error from iCloud.

## [0.29.0] - 2026-09-27

### Added

- When this Mac is your Hub, your phone is notified of new replies while Noodle for iPhone is closed.

### Changed

- Opening a picture or file from a message lets you page through the message's other files in the same preview, with its arrows or the arrow keys.
- Conversations read on another device are read here too, for bots on a Noodle Hub and, when this Mac is your Hub, for the bots on this Mac. Reading here clears them on your other devices.

## [0.28.2] - 2026-09-27

### Changed

- The first launch opens on a welcome: the Noodle wordmark writes itself across the window, and Continue brings up setting up your first bot in the same place. Help > Set Up a Bot… opens it again.

### Fixed

- The Shared button shows each noodlet with the name and picture its card already shows in the conversation, instead of “Noodlet unavailable”.
- When this Mac is your Hub, it sends each picture's size with it, so Noodle for iPhone keeps its place in a conversation while pictures load.
- When this Mac is your Hub, live views keep up on a slow or busy connection: video gets lighter to fit the link instead of arriving seconds late and stuttering.
- Usage no longer counts a Claude bot’s earlier tokens and cost again each time the bot restarts. Usage recorded before this fix still includes the repeats.

## [0.28.1] - 2026-09-26

### Fixed

- Fix a crash when a tool connection fails while Noodle is showing or updating its tools.
- Connect to a Noodle Hub whose bot list or live views are large, such as bots with photo pictures, instead of stopping at “The message is too large.” Bot pictures and tool icons now come apart from their lists, each fetched once and kept, so lists stay quick however many pictures they show.

## [0.28.0] - 2026-09-26

### Added

- Reach the bots on this Mac from your phone: turn on Let My Devices Reach This Mac in Settings > Hub and add the phone with its code. The Mac appears there like a Noodle Hub with your own bots, at home or away, as the router forwards its port or through an address you set. Nobody else can join, and the Mac stays awake while it is on.
- Connect Replit in Settings → Tools → Add Tools, so bots can work with your Replit apps.
- Give a bot on a Noodle Hub tools from that Hub in Edit Bot > Tools. Connections you add there are yours on the Hub and are signed in there, so they work with this Mac closed; your browser opens here only to sign in. Choose which of them each bot may use.
- Open a noodlet a bot on a Noodle Hub shared to use it live in a floating panel here, like a preview; it runs in Noodle Applet on the Hub's Mac.
- Open a browser or computer card from a bot on a Noodle Hub to watch it live in a floating panel here, like a preview, and click, type and scroll in it. A browser shows its tabs, navigation buttons and address bar above the page, so you can switch, close and open tabs and go somewhere new. A computer without a desktop shows the bot's terminal, where you can type. Both keep running on the Hub's Mac.
- Give a bot on a Noodle Hub browsers on that Hub in Edit Bot > Browsers. New Browser… makes one in Noodle Browser on the Hub's Mac; it is yours there and reaches only the bots you choose.
- Make and delete browsers from Edit Bot > Browsers: New Browser… sits next to the browsers you add, and right-clicking a browser deletes it with its sign-ins and history. It needs the latest Noodle Browser.
- Give a bot on a Noodle Hub computers on that Hub in Edit Bot > Computers. New Computer… makes one in Noodle Computer on the Hub's Mac; it is yours there and reaches only the bots you choose.
- Make a computer for a bot without leaving Noodle: New Computer…, next to the computers you add to a bot in Edit Bot > Computers, creates one from Noodle Computer's templates and adds it to the bot. Right-click a computer to delete it; it moves to the Trash. It needs the latest Noodle Computer.
- Let bots convert images with the Vision tool. It writes a JPEG, PNG, HEIC or TIFF copy that is turned upright and can be shrunk, so a bot can use an HEIC photo you send even when its model or tools cannot open HEIC. Your original is kept.

### Changed

- Noodle Hubs you joined are in the new Settings > Hub, beside this Mac, instead of in Companions.
- Bots build and open noodlets only from their own workspace, never from another bot's folder.
- Live views of a Noodle Hub bot's browser, computer or noodlet stream as video, so they move smoothly, and your clicks and typing travel on the same connection, in order. Each picture is sent as soon as it is ready and no larger than your window; on a slow connection old pictures are skipped rather than shown late. While one is open, its bot waits: it cannot use that browser, computer or noodlet until you close the view. When the Hub cannot open one, the window says why.
- Share browser tabs and computers as links with a picture, as noodlets already are, instead of .noodlebrowser and .noodlecomputer files. Clicking one opens that tab or computer in its app, or live when the bot runs on a Noodle Hub. Cards already in your conversations become links the first time Noodle opens.
- Voice messages to bots on a Noodle Hub keep their transcript and waveform, both ways.
- Choose a Noodle Hub harness for a bot as soon as Noodle opens. Noodle remembers what each Hub last said it lends instead of waiting for the Hub to answer again.

### Removed

- Bots on a Noodle Hub no longer use the tools on this Mac, so they work with this Mac closed. Their Tools, Computers and Browsers tabs list the Hub's.

### Fixed

- Long conversations with bots on a Noodle Hub, or on a Mac you reach as one, come over a page at a time, and their cards fetch their pictures on their own, instead of failing to load as one answer.
- Settings is wide enough to show all its tabs, instead of hiding the last ones behind a menu.
- A bot on a Noodle Hub shows here when it is working, as it does on the phone, instead of always looking ready.
- Sandboxed Antigravity bots can run commands again. They can open only their own terminals, not yours.
- Settings no longer grows taller than your screen: a long tab, such as Harness with many harnesses, now scrolls so you can reach the bottom. Harness setup actions such as Install and Install Manually… are compact links.
- Opening Noodle, Noodle Browser, Noodle Computer, Noodle Applet or Noodle Hub again brings the copy already running to the front instead of starting a second one on the same data, however it is started.
- Delete a removed tool connection's sign-in from Keychain even when the first try fails. Noodle tries again until it is gone.
- Paste an image copied from Preview or another app with ⌘V to attach it. Paste used to stay greyed out unless a file was copied.

## [0.27.0] - 2026-09-25

### Added

- See what each bot spends in the new Usage window (**Noodle → Usage**, ⇧⌘U), also opened from a bot's profile. It charts tokens or cost over 7 days, 30 days or 12 months, stacked by bot, harness or model, with totals, cache hits and a breakdown table. Tokens are recorded from now on for Claude Code, Codex, Grok Build, FX and OpenCode, and cost for Claude Code.
- Sign Claude Code in to more than one account. Profiles… under Claude Code in Settings > Harness adds a profile, and Sign In… opens Claude's sign-in page in your browser. Choose the profile for a bot in Edit Bot > Harness. Each profile keeps its own login and Claude Code settings, apart from the ones in your home folder.
- Show Apple Maps links in a conversation as a map: directions draw the route, places and searches show a pin. Click the card to open it in Maps.
- Give every bot a Maps tool. It finds places, turns addresses into coordinates and back, and plans driving, walking, cycling and transit routes with Apple Maps, with distances, travel times and turn-by-turn steps. Each answer carries an Apple Maps link that shows as a map in the conversation.
- Join Noodle Hubs from Settings > Companions, such as a friend's and one of your own. Join takes the invitation as a link to paste, a picture of its QR code to choose, drop or paste, or the camera; opening an invitation link starts the same. Each Hub you join gets its own row showing whether it is connected, your user and plan, and which harnesses your plan lends, and Leave forgets it. While Noodle runs it checks in with every Hub each minute. Scanning asks for camera access the first time.
- Keep a bot on a Noodle Hub. New Bot's harness list includes what each joined Hub lends; a bot made with one runs on the Hub, keeps its conversation there, and appears here like any other bot, with replies arriving as they are written. It is yours alone on the Hub and follows you to your other devices. Editing or deleting it here changes it on the Hub. Files you attach travel to the bot, and files it sends come back. It uses the tools you give it in Edit Bot on this Mac, such as calendars, reminders, connections, computers and browsers: the Hub asks this Mac to run each call, so they work while Noodle is open here. Tools that take a file from the bot's folder and noodlets are not available to it yet.

### Changed

- Write the Noodle wordmark on the website a stroke at a time, as the scenario films do. It shows at once when the visitor asks for reduced motion.
- Show each harness's location and version on one line in Settings > Harness, so the list is shorter.
- Open a scenario without its film backdrop and title cards. They now appear only when recording or taking shots with `scripts/scenario.sh --video` or `--shots`.
- Open a bot's Activity window scrolled to the latest output, so there is no need to scroll down. When you scroll up, a round arrow button at the bottom takes you back to the running output.

### Fixed

- Open the conversation picker (⇧⌘Space) without a wobble. It now appears at once, like Spotlight.
- Name noodlets in the Shared list the way their conversation cards do, with the same preview. They used to show as "Noodlet.webloc", and an unavailable one now says so.
- Keep every bot on a shared harness login signed in. When one bot refreshed the login, the others were left holding a spent token and failed, for example with Codex's "workspace routing discovery unauthorized (401)". A refreshed login now reaches the other bots and the harness itself, and Noodle refreshes a Codex login before its bots would all try at once. This covers Claude Code, Codex, Grok Build, FX, Muse Code and Antigravity.
- Sign a profile in again from its ⋯ menu in Settings > Harness > Profiles…, for a login the service no longer accepts even though it still reads as signed in.
- Never run two copies of the same bot. A copy left running after Noodle's agent host crashed or was restarted could keep working alongside the new one and overwrite its files. Starting a bot now stops any copy left behind first. If the other copy can't be identified as that bot, the bot doesn't start.

## [0.26.0] - 2026-09-24

### Added

- Pin bots and groups to the top of the sidebar. Choose Pin from a conversation's context menu to move it under a Pinned header, which appears only while something is pinned. Pins stay across restarts.
- Reopen shared computers, browser pages and noodlets from the Shared button at the right end of the toolbar. It appears once something has been shared and lists each one once, newest first, with its preview and type.

### Fixed

- Let a Codex profile sign in again after its saved login stops working. Sign In… used to stop at "Could not check sign-in status" when Codex could no longer read the old login, for example after its refresh token was used up. It now starts a new sign-in, and a failed status check includes the reason Codex gave.
- Put the scroll bar at the edge of the calendar and reminder list chooser. It used to sit right after the longest list name.
- Open the right conversation at the right message when a notification is clicked. A click used to do nothing if the main window was closed or the click launched Noodle, and it never scrolled to the new message. It now opens the conversation where it is shown, or in the main window, and scrolls to the message.
- Send attached files with a voice message. Files added before recording used to stay behind in the message box; they now go out with the recording. Typed text still stays in the box.
- Centre the website’s top links on the page. They used to sit between the logo and the Download button, off to one side.

## [0.25.0] - 2026-09-24

### Fixed

- Take the Reminders grant the first time it is given. macOS hands back the access and then keeps reporting
  that it was never asked, which left the Reminders tool row on "Allow access to choose reminder lists"
  however often the button was pressed, and kept the bot's lists out of reach. The grant now stands, and a
  request that genuinely fails says why instead of falling silent.
- Stop a stuck microphone from freezing Noodle. After a USB microphone reconnects, macOS can leave its audio input
  hanging indefinitely; Noodle used to wait on it and spin. Recording now gives up after a few seconds with
  "The microphone isn’t responding" and the rest of the app keeps working.
- Remove a coordinate system from the conversation transition, a further cause of message text that appears upside down until the conversation is switched away from and back.
- Keep a noodlet quiet while it is out of sight. A noodlet a bot runs in the background or headless no longer plays sound on the Mac: HTML pages are muted until they are shown and muted again when they are hidden, and a Swift noodlet started outside the foreground runs without audio output. A noodlet granted the microphone keeps its audio.
- Open a noodlet in the foreground when it is clicked, whatever the bot left running. A background page is shown and unmuted; a Swift noodlet or a headless test session, which cannot gain sound or normal data after it launched, is closed and started again in the foreground.

### Added

- Add `messenger tool vision cutout`, which removes the background from an image in the bot's workspace and writes the subject on transparency as a PNG. It can keep every subject or just one, and trim the result to what it kept. Like the other vision tools it runs on this Mac and sends nothing anywhere.

## [0.24.0] - 2026-09-22

### Changed

- Offer OpenAI, Anthropic, Meta and xAI as tiles in Set Up Your First Bot, with their harness and its state on this Mac. The other harnesses are listed under Other, which opens by itself when one of them is the best choice.

### Added

- Give bots the calendars and reminder lists on this Mac. The bot editor's Tools tab assigns them beside tool connections: a bot can read what it was given, and create, change and delete events and reminders in those calendars and lists only. Noodle asks macOS for access the first time, separately for calendars and for reminders.
- Add Perplexity to the tool catalogue in Settings > Tools > Add Tools. Sign-in uses Perplexity's browser OAuth, and bots get web search with sources.

### Fixed

- Open the sidebar at its intended width. It came up at the narrowest width the system allows, with bot names cut short, until it was dragged wider.
- Keep Sign In usable in Settings > Harness while other harnesses or version lookups are still being checked. It waits only for that harness's own sign-in check.
- Pause a Claude Code bot for sign-in when its login has expired, instead of reporting it ready and retrying every heartbeat. The harness shows Needs attention, and Kick resumes the unfinished turn after signing in.
- Keep a message still when a reaction lands on it. The transcript now always leaves room for the badges, so a message no longer jumps down as one appears or disappears.

## [0.23.1] - 2026-09-21

### Added

- Show which conversations have unread messages in the conversation picker: a blue dot before the name, the same dot as the sidebar.

### Fixed

- Stop asking for the login keychain password when a restricted FX bot starts. FX recreates its login item when it refreshes, which dropped Always Allow each time.
- Keep typing in the message field responsive in long conversations. Each keystroke used to redraw every visible message.
- Stop searching every visible message for a link again whenever the conversation redraws, such as when a message arrives or while scrolling.
- Open long conversations faster. Noodle used to build every message of the conversation when it opened, not only the ones on screen.

## [0.23.0] - 2026-09-21

### Added

- Give each Noodle Computer an optional description of what it is for. Assigned bots receive it with the computer's name from `computer list` so they choose the right computer; the bot editor's computer picker shows and searches it. Preview cards never include it.
- Add Google Antigravity as a harness. Noodle finds `agy` at `~/.local/bin/agy` or installs it from Google, checking the published SHA-512 and Google's signature, lists its models, and runs restricted and unrestricted bots that resume their conversation. Sign in by running `agy` in Terminal. Antigravity supports profiles, each a separate home with its own sign-in. An urgent message waits for the current turn to end, because Antigravity cannot be interrupted.
- Show whether a bot is working in separate and floating conversation windows: the picture in the window title now carries the same status dot as the sidebar (blue working, green ready, red failed, grey otherwise). Hover it for details.
- Turn Open into Update in Settings > Companions when a companion is behind its feed. It opens the companion and starts its update check, so the update is offered without a second step. Companions released before this still get Open.
- Add a Show in Main Window button to the title bar of separate and floating conversation windows. It closes the window, ends floating, and selects the conversation in the main window, reopening the main window if it was closed.
- Give every bot a built-in `tips` skill with advice for situations it cannot resolve alone. The first tip: when the sandbox blocks a command, file operation, install or network request, the bot stops retrying, works in an assigned computer if it has one, and otherwise asks you to assign it one in Edit Bot → Computers. A second tip covers a tool connection that needs sign-in. Every bot's generated `AGENTS.md` now has a short Sandbox section, so all harnesses learn what a restricted bot can write, not only Codex. Codex bots no longer get extra access guidance that other harnesses lacked, and tool connection skills point at the tips instead of giving their own advice. A custom skill named `tips` is kept.

### Changed

- Show the actions of each row in Settings > Harness (Profiles, Update, Remove, Local Models, Sign In), Settings > Tools (Connect, Edit, Remove) and Settings > Companions (Open, Install) as links instead of buttons, without the trailing ellipsis, so the lists take less room.

### Fixed

- Stop macOS asking for the login keychain password every time a restricted Claude Code bot starts, even after Always Allow. Noodle Agent Host now reads the `Claude Code-credentials` item the way Claude Code does, which needs no prompt.

## [0.22.0] - 2026-09-21

### Added

- Let bots mark a major milestone with fireworks: `messenger --effect fireworks` plays rockets that burst over the chat. Like confetti, it plays once in the foreground chat and shows a still 🎆 under Reduce Motion.
- Keep a conversation above other apps: Float on Top, in the sidebar menu or a conversation window's menu, holds it over every Space and full-screen app at a smaller minimum size, blurs what is behind it in place of the background, keeps only the close button, and floats again after relaunch. Open in New Window returns it to a normal window. Press ⌃⌥Space in any app (change it in Settings > Keybindings), or choose Conversation > Choose Conversation…, to pick a bot or group from a grid and land it as a floating window by the pointer. Open floats are listed first with a badge, and new ones step aside so they do not hide each other. The Conversation menu also has Open in New Window and Float on Top for the current chat.
- Add Settings > Chat > Keep one floating conversation, off by default. When on, floating another conversation closes the open float and takes its exact place and size.
- Show the bot's or group's picture beside the name in the title of separate and floating conversation windows.
- Put the caret in the message field whenever a conversation window opens or is brought back, floating or not.
- Press Return (↩) in a live capture preview to add the frame to your message, so a capture runs from the keyboard: arrows, Return to open a source, Return again to capture.

### Changed

- Make the status under your messages mean something: a message shows Sent until a bot's harness fetches it, then Delivered. In a group it is delivered once any member fetches it. Messages shared from other apps, which stayed on Waiting for harness, follow the same rule.
- Ask for confirmation before turning on Unrestricted access or Apps for a bot in Settings > Sandbox. Turning either off still applies at once.
- Show a reset button beside each changed shortcut in Settings > Keybindings, so one command can return to its default without restoring them all.
- Accept Option (⌥) alone as the modifier for any shortcut in Settings > Keybindings, such as ⌥Space. Shift alone or no modifier is still rejected.
- Rename the Settings > Update button to Install Update… once a newer version is found. The app menu keeps Check for Updates….
- Leave development test fixtures out of the released app, which makes it smaller. They remain in Noodle Dev.

## [0.21.0] - 2026-09-20

### Added

- Give every bot on-device image tools: `messenger tool vision ocr`, `classify` and `barcodes` read text, labels, barcodes and QR codes from an image in the bot's workspace, so models that cannot see images can still use them. The tools run in a sandboxed extension with no network or file access; Noodle opens the image for it.
- Let one script use every tool Noodle provides: `messenger tool --run FILE` and `--eval CODE` work without naming a provider, and `tools.call(provider, name, input)` chains results between them, such as reading a browser screenshot with Vision and writing the text to a tool connection. Noodle checks each call exactly as it checks a single command.
- Provide tool connections through `messenger tool`, one provider per connection, with its resources as the tools `mcp-resources` and `mcp-read-resource`, scripts as `--run FILE` and `--eval CODE`, and JSON arguments on standard input with `--input -`. A connection is assigned to a bot as a whole and Noodle checks that before and after every call. Nothing a remote server sends can make Noodle open workspace files for it or post into a conversation.
- Save images, audio and other binary results from any tool as files under `.noodle/tool-attachments` in the bot's workspace, not only results from tool connections.
- Provide assigned computers through `messenger tool computer`, from a bundled Computer tool extension that talks to Noodle Computer directly. Noodle still decides which computers a bot may use: it checks the computer named in every call, filters the list, answers the extension again immediately before a command or staged upload is sent, withholds a result if the computer was unassigned meanwhile and then closes the bot's terminals there, and posts a preview card only into a conversation the bot belongs to. Requires the next Noodle Computer release, which accepts the extension's connection.
- Provide assigned browsers through `messenger tool browser`, from a bundled Browser tool extension that talks to Noodle Browser directly. Noodle still decides which browsers a bot may use: it checks the browser named in every call, filters the browser list, withholds a result if the browser was unassigned while the call ran, and posts a page card only into a conversation the bot belongs to. Requires the next Noodle Browser release, which accepts the extension's connection.
- Teach bots `messenger tool`, one command that lists the tools Noodle provides to a bot and calls them, with options typed from each tool's schema. Tool extensions bundled with Noodle are discovered automatically, and each one appears in the bot's workspace as a skill generated from its own description.
- Set Up Your First Bot opens the first time Noodle starts with no bots. It lists each harness with its state on this Mac, installs the one you choose if it is missing, signs you in, and creates the bot once you name it. Not Now closes it, the empty main window keeps a Set Up Your First Bot button, and Help > Set Up a Bot… opens it at any time.
- Teach bots that native noodlets run confined to their own files and reach user-selected files through `NoodletContext.files`.
- Teach bots to keep noodlet API keys in the new per-noodlet secrets store instead of source or data files.
- Teach bots the Applet skill's new `noodlet typecheck` command, which checks any Swift file or folder without building a noodlet, and the `permissions` manifest key for microphone, camera, speech recognition and screen recording.
- Install Codex, Claude Code, FX, Grok Build, Muse Code and OpenCode from Settings > Harness without Terminal. Install downloads the provider's current release into Noodle's storage, where it is checked against the provider's Apple code signature before it can run, and the row then reads Installed by Noodle with Update and Remove… beside it. A harness you installed yourself always takes priority: Noodle never installs over it, and deletes its own copy at the next launch once yours appears. Noodle keeps its own copies up to date, which Update harnesses installed by Noodle automatically turns off, and returns to the previous version if a new release does not work with Noodle. Install Manually… keeps the Terminal command.
- Sign Codex, Grok Build and Muse Code in to more than one account. Profiles… under the harness in Settings > Harness opens the list, each profile with its own sign-in kept in Noodle's storage, and Edit Bot > Harness chooses which one a bot uses. System remains the default and is the harness login already on this Mac. Grok Build and Muse Code profiles sign in with a device code shown in Noodle, without Terminal. An unrestricted bot on a profile uses that profile's harness configuration instead of the one in your home folder. Deleting a profile returns its bots to System.
- Share folders outside the workspace with a bot in Edit Bot > Harness, each as Read & Write or Read Only and with an optional description of what it is for. A restricted bot's sandbox opens only those folders in addition to its workspace, and they are listed with their descriptions in the bot's generated `AGENTS.md`. Saving restarts the bot. Noodle's own storage and the whole disk cannot be shared.
- Import and run Gemma 4 local models, and offer Gemma 4 E4B in Local Models. Noodle loads the text model only; the checkpoint's image and audio weights are copied but unused.
- Offer Qwen3 1.7B and Qwen3 14B in Local Models alongside Qwen3 4B Instruct and Qwen3 8B. The list is now titled Available and runs from smallest to largest, each model has a one-line description of what it suits and the memory it wants, and the best fit for this Mac's memory is tagged Recommended.

### Changed

- Require macOS 26 or later, as Noodle Browser and Noodle Computer already do. Tool extensions are discovered with system APIs introduced there.
- List the tools Noodle provides under one Tools heading in each bot's instructions, generated from the skills its tool extensions supply, instead of separate fixed notes for browsers and computers.
- Remove the `mcpshim` command and the per-connection skills written around it. Bots use `messenger tool CONNECTION` with the same JavaScript API; Noodle removes the old skills, their `mcpshim` links and the request folder from each bot's workspace, and keeps any files a bot added there. Binary results now go to `.noodle/tool-attachments`; files already in `.noodle/mcp-attachments` stay where they are.
- Remove the separate `browser` and `computer` commands and their hand-written skills. Bots use `messenger tool browser` and `messenger tool computer` with the same tool and option names, including `present`; Noodle removes the old skills and their request folders from each bot's workspace. `computer present` now always names the computer with `--computer`, also when it names a terminal, so the assignment is checked before anything runs.
- Register 0.21.0 as an update milestone. Installations older than 0.21.0 receive it before any later release, so it can remove the skills, command links and request folders earlier versions wrote into bot workspaces.
- Retire the 0.13.0 storage migration and the 0.14.0 Backstory import. Updates already pass through both releases; a bot package older than either is left unchanged and startup names the release to run first.
- Sign Grok Build and Muse Code in to their system account from Settings > Harness with a device code shown in Noodle, as their profiles already did. Terminal is no longer needed.
- Ask for confirmation before removing a tool connection, computer, browser or shared folder from a bot in the bot editor. The removal still applies only when the bot is saved, and the tool, companion or folder itself is kept.
- Remove the explanatory footer beneath the companion list in Settings > Companions.
- Show installed models in Local Models the same way as the Available list, with their description, size and details link, and drop a model from Available once it is installed.
- Remove Messenger's `--get-latest --inline-images` option, which returned images to bots as base64 data. Every harness now reads the inbox with plain `--get-latest` and opens image attachments from their `absolutePath`, which keeps large image data out of a bot's context.

### Fixed

- Interrupt a busy bot when a message asks it to stop, even when Apple Intelligence is slow to start. Automatic delivery gave the model 10 seconds to decide, which a cold model often missed, so the message waited for the turn to finish. It now has a minute.
- Check OpenCode's latest release again in Settings > Harness. Noodle rejected the provider's release information whenever its rollout flag was off, so OpenCode showed "Could not check the latest release" and never offered an update.
- Reclaim the partial files of a local model download or import that was interrupted by a crash or force quit. Noodle now deletes them at launch and before the next download or import, so they no longer hold disk space or count against the free-space check.
- List a local model whose stored information is damaged as Unreadable Model in Local Models so its weights can be removed; it previously disappeared from the list while staying on disk.
- Stop restricted FX bots from logging a "skill discovery warning" on their first prompt. FX reported every account folder above the workspace that the sandbox hides, such as `~/.claude/skills`, as bot output. Noodle now leaves those out of the activity log and still shows problems with the bot's own skills.
- Limit the height of the affected-bots list that opens from a harness's status in Settings > Harness and scroll it when many bots need a kick; it previously grew past the screen with no way to reach the bots at the bottom.
- Keep each harness's buttons on one line in Settings > Harness. Sign In previously sat on its own line below Profiles, Update and Remove.

## [0.20.0] - 2026-09-19

### Changed

- Move Noodle Browser's Create button into the sidebar's toolbar, after the sidebar toggle and apart from Back and Forward; it hides with the sidebar.
- Move the Create button into the sidebar's toolbar, after the sidebar toggle, on macOS 26 and later; it returns to the window toolbar while the sidebar is hidden.
- Move Noodle Applet's Open Noodlet button into the sidebar's toolbar, after the sidebar toggle, on macOS 26 and later; it returns to the main toolbar while the sidebar is hidden. It now uses the suite's plus icon.
- Move Noodle Browser's Edit Browser button after the view picker, beside Mute and Pause Agents.
- Tighten the corner radius of Noodle Browser's content panel and selected tab so each sits evenly inside the corner around it.
- Give Noodle Browser's History and Bookmarks a larger, rounder search bar, and replace the bookmark plus button with an Add button, and drop the ellipsis from History's Clear button.
- Open Noodle Browser's History and Bookmarks entries in a new tab instead of replacing the page in the current tab.
- Give Noodle Browser's Downloads the same search, list and paging as History and Bookmarks.
- Delete single Noodle Browser history entries and downloads from their right-click menus, alongside the bookmark Edit and Delete items; every delete asks for confirmation, and deleting a download also removes its stored file. Clicking a completed download saves it.
- Make Noodle Browser's address bar wider and slightly taller.
- Keep Noodle Browser's bookmark Add button enabled on a blank tab, where it starts an empty bookmark.
- Open Local Models with the installed models and the last known support check already in place instead of a brief checking state, and animate the sheet when its height changes.
- Remove the sharing note below the bot editor's Computers list.
- Replace the bot editor's Effort slider with a glowing gradient track whose colour and sparkles build as the effort rises. It snaps to each supported effort, stays still with Reduce Motion, and remains a standard slider to VoiceOver.
- Start Create Image from the still conversation background being previewed, however it was chosen, instead of only from Photos and generated images.

### Added

- List the macOS permissions Noodle uses in a new Settings > Permissions tab: Microphone, Screen Recording and Notifications, each with whether it is allowed. A permission macOS has not asked about yet has a Request button; one that was refused opens its System Settings pane. The tab is badged with the number of refused permissions on macOS 26 and later; permissions never requested are not counted. Statuses are rechecked when Settings opens and when Noodle becomes active again.
- Show when a newer Noodle is available in Settings > Update, and badge the Update tab on macOS 26 and later. Noodle asks its updater when Settings opens, without offering the update; versions you chose to skip are not announced.
- Badge the Harness and Tools tabs in Settings with the number of harnesses and tools that need attention on macOS 26 and later. A harness counts for a failed check, a failed bot, a required update, or an available update; a tool counts when its row shows Needs attention. Harnesses are now checked when Settings opens instead of when the Harness tab is first selected; harnesses that are not installed or not signed in are not counted.
- Show when an installed companion app has a newer release in Settings > Companions, beside its version, and badge the Companions tab with the number of companions that are behind on macOS 26 and later. Noodle reads each companion's own update feed when Settings opens, at most every six hours, or on Check Again; the companion still installs its own updates, and builds with updates turned off are not checked.
- Give each Noodle Browser an optional description of what it is for. Assigned bots receive it with the browser's name from `browser list` so they choose the right browser; the bot editor's browser picker shows and searches it. Page-preview cards never include it.
- Open a new tab by double-clicking the empty space in Noodle Browser's tab bar; double-clicking a tab still only selects it.
- Choose a macOS system wallpaper as a background in Noodle, Noodle Browser, Noodle Computer and Noodle Applet. Choose Background opens a System Wallpapers dialog showing thumbnails of the wallpapers already on this Mac, including dynamic ones, macOS's bundled video wallpapers and downloaded aerials, which play as animated backgrounds; clicking one chooses it. Wallpapers that System Settings has not downloaded are left out, and a Wallpaper Settings link opens System Settings to download more; the dialog refreshes on return. Reading downloaded wallpapers adds read-only sandbox exceptions for macOS's downloaded-wallpaper and aerials folders.

### Fixed

- Keep Noodle Browser, Noodle Computer and Noodle Applet out of the Dock and app switcher when Show in Dock is off; opening one of their windows or a request from Noodle no longer brings the Dock icon back.
- Keep the Read more reader open after saving an annotation so more annotations can be added.
- Keep Noodle Browser's Downloads title at the same height as the History and Bookmarks titles so it no longer shifts when switching views.
- Build Noodle Applet with the selected Xcode SDK recorded in the app, so builds made with Xcode 27 keep the current macOS appearance instead of falling back to the legacy one.
- Import bot icons from Photos items that do not offer generic data, using the same image transfer as backgrounds.
- Keep the bot icon editor's Done button disabled while a chosen image is still loading, so it cannot save the previous icon.

## [0.19.0] - 2026-09-18

### Changed

- Keep long user and bot messages compact with a Read more popover, and turn large text pastes into text attachments without replacing the draft.
- Move affected-bot details and Kick actions in Harness Settings into a popover opened from the harness status label.
- Give the website’s reusable MacBook image a blank black display while retaining the separate screen overlay.
- Make DMGs the primary release-page and website downloads, with ZIPs retained as an alternative.
- Clarify Browser skill sharing choices, put clickable page previews near the top, and direct agents to current help before claiming a capability is unavailable.
- Use Computer’s shared assignment picker for bot browsers: Add Browsers, searchable choices, circular custom icons and removable assigned items.
- Simplify Noodle Browser creation and use independent per-browser backgrounds with the suite’s appearance controls.
- Align Noodle Browser with Computer and Applet: sidebar-based browser selection, suite appearance, native menus and matching Settings/Update flow.

### Added

- Add a Noodle Suite installer assembled from published app releases, with checksum-verified archive caching and reuse of unchanged Suite snapshots.
- Let agents discover and invoke website WebMCP tools through the Browser CLI or JavaScript, with authenticated sessions, JSON arguments and explicit human form handoffs.
- Ship a signed, notarized DMG alongside the ZIP, with large app and Applications icons and a drag-to-install layout.
- Give browser agents virtual mouse commands for element hovering and clicks, with pointer state in CLI responses and guidance in the managed Browser skill.
- Document Noodle Browser setup and connect its releases to the suite's shared publication and recovery process.
- Add OpenCode v2 with its official logo, native installation and version checks, model/effort selection, ACP session recovery, and restricted per-bot credential, database, and cache storage.
- Let agents present browser pages as preview attachments that open the saved page in its assigned Noodle Browser profile, with separate Dev/normal reference files.
- Add standalone symbol SVGs and automatically compose the full icon SVG, PNG sizes and packaged macOS icon on every build.
- Add Noodle Browser’s Build & Launch Dev Runbar entry, matching Computer and Applet.
- Add Noodle Browser: create persistent WebKit browsers, sign in and assign them to bots, with background scripting, screenshots and workspace file transfers.
- Let bots search their assigned browsers’ persistent history and manage bookmarks through Noodle Browser, with separate Dev and normal app packaging.

### Fixed

- Support selected-text annotations and the Annotate Region shortcut inside long-message reader popovers.
- Prevent intermittent Computer lifecycle test timeouts when mailbox change notifications arrive after the initial request scan.
- Require a focus click before interacting with an inactive window's content, preventing accidental link and attachment opens in conversations.
- Let Browser scripts and WebMCP argument files be read directly from the bot's workspace while rejecting symlinks, oversized files and paths outside it.
- Report OpenCode’s structured provider failures accurately while preserving the saved session and unfinished work for Kick recovery.
- Wait for OpenCode’s online model catalogue refresh so newly available models appear in the picker and can be selected when a bot starts.
- Align the conversation transition surface with the transcript's coordinate system to prevent vertically mirrored message text, retaining the existing Markdown renderer and text selection.

## [0.18.1] - 2026-09-17

### Fixed

- Clear unread indicators immediately when focusing or interacting with a conversation in the main window or a popped-out chat, including clicks, scrolling, typing, gestures, attachment drops, sends, and incoming replies while that chat is active.
- Shorten the conversation's top shadow and content fade to keep the header avatar clearer while preserving the soft toolbar transition.
- Keep helper processes and standalone UI test fixtures out of the Dock and app switcher by default.

## [0.18.0] - 2026-09-17

### Added

- Add JavaScript workflows to `mcpshim` with macOS JavaScriptCore, synchronous MCP calls, JSON output, console diagnostics and error traces, workspace file support, and bounded execution without an additional runtime.
- Add an Apps switch beside Unrestricted in Sandbox settings for Codex and Claude Code. Account apps default to off, are remembered separately for each bot and harness, and have a clickable explanation and lowercase access status.
- Add Gmail MCP connections for reading mail, creating drafts and managing labels, with native Google sign-in and separate accounts. Mark experimental integrations and list them last in the catalogue.
- Add separate experimental Google Docs, Drive and Calendar MCP connections for document editing, file access and creation, and calendar event management.

### Changed

- Use Dev names for development apps, sharing links and Runbar entries, and export development Computer attachments as `.noodlecomputer-dev`.
- Rename Security settings to Sandbox, make the Unrestricted heading open its explanation, and add a matching clickable Heartbeat heading above the bot switches.
- Consolidate MCP connection, catalogue and Google Workspace documentation into one guide.
- Keep documentation public-facing, consolidate gateway guidance, and remove internal review and debugging narratives from user guides.

### Fixed

- Prevent an exiting harness from terminating Noodle when the app writes to its input pipe.
- Restore cached link preview titles and images immediately when conversation rows reappear, without replaying the loading animation.
- Pair Noodle Dev only with Applet Dev, preserve applet link environments in conversations, and generate local document and CLI guidance for local bots.
- Pair Noodle Dev exclusively with Noodle Computer Dev for discovery, document opens and authenticated connections, keeping development computers separate from the installed apps.
- Restrict development launchers and the local installer to isolated app identities; remove the production-data launch option.
- Reduce idle CPU usage by scanning bot mailboxes when their directories change, with periodic recovery checks instead of repeated idle directory walks.
- Show MCP HTTP failures and actionable access errors instead of directing failed connections back to the same Settings screen.

### Removed

- Remove the development registration audit and dated MCP gateway notes, repairing their documentation links.

## [0.17.0] - 2026-09-16

### Added

- Save MCP binary results as workspace files automatically, accept `@file` JSON input references (`@@` for a literal `@`), and expose resource listing/reading with `--raw` result output when needed.
- Open bot profiles from member avatars in New Group and Group Info, with Message and Edit actions, and confirm before removing a member with the X button.
- Show clickable bot avatars in Security and Heartbeat settings, opening the existing profile with Message and Edit actions.
- Enable restricted Claude Code bots with private login and session storage, normal native tools under Noodle's process sandbox, and a working unrestricted-access switch. Verify native startup, tools, Messenger, outside-file denials, and resume with an offline API fixture.

### Changed

- Widen Settings so all tabs fit alongside the Conversation label.
- Rename the Chat settings tab to Conversation to match the menu.
- Remove the Bots heading from Heartbeat settings.
- Rename Autonomous access to Unrestricted across settings, runtime messages, and current documentation. Keep the orange label and make both access labels open a popover explaining their permissions.

### Fixed

- Restore popped-out conversations and their window positions and sizes after quitting or unexpectedly exiting the app, while keeping explicitly closed windows closed.
- Prevent false Claude Code “Update required” warnings when its help output is truncated through a pipe, and treat oversized help as an incomplete check instead of missing support.
- Fix local and Runbar launches stopping after packaging when Agent Host verification encounters a broken pipe.
- Recheck Applet broker sessions and conversation access after asynchronous work, preventing queued requests and result payloads from surviving access revocation.
- Keep background changes in Edit Bot and Group Info pending until Save, discard them on Cancel, and preserve the original background if saving settings fails.

## [0.16.2] - 2026-09-16

### Changed

- Simplify the website to one landing page with native system typography, a centered MacBook preview, a Download button, and a smooth dark gradient.
- Give activity windows the preview panel’s rounded frame and single close control, with edge resizing and no maximise, minimise, or full-screen actions. Keep compact logs, context-menu commands, and plain-dash titles.

### Added

- Drop images and videos from Finder or a browser directly onto the conversation background preview, including direct media links, using the same importer and drop target as Computer and Applet.
- Show a bot’s live activity in a floating log window from its context menu, with recent in-memory history, selectable output, and context-menu commands to copy, clear, and follow the log.

### Fixed

- Keep the composer avatar fix compatible with macOS 26 SDK builds used by release validation.
- Remove development-only Metal toolchain framework search paths from packaged apps.
- Prevent release checks from failing with broken-pipe errors while verifying updater signatures and bundle linking.
- Label Apple/local-model turn setup as “Preparing turn” so cached model reuse is not reported as a fresh model load.
- Suppress settings scrollbar flashes during tab changes and dynamic window resizing on macOS 27, restoring indicators after the layout settles.
- Show Apple/local-model tool calls, command output and exit status, file errors, durations, and recovery steps in the Activity window as they happen.
- Disable Writing Tools in the message composer to suppress the floating Siri control on macOS 27.
- Load the workspace's complete `AGENTS.md` and discover skill names, descriptions, and paths on every Apple/local-model wake, including resumed sessions. Include managed and user-created skills in the system instructions while leaving full skill instructions available to read on demand.
- Let Apple turns continue while generation or tools make progress, with a five-minute inactivity timeout and a 30-minute overall limit. Resume interrupted local-model work with recovery settings, bound optional thinking attempts, and preserve history when summaries fail.
- Recover empty or truncated Apple/local-model replies in the existing session, preserve completed tool results, and disable optional MLX reasoning during recovery. Bound generation loops, warn on repeated actions, and checkpoint tool rounds before continuing.
- Recover bots after saving tool or computer assignments during active work: wait for runtime shutdown to finish and let Kick retry an unconfirmed stop while preserving the session and unfinished work.
- Restore bot avatars in the composer @ menu on macOS 27.

## [0.16.1] - 2026-09-15

### Changed

- Replace Image layout with Attachment layout for all message attachments, including annotations, documents, and voice messages, with Wrap as the default and Vertical and Stack options.
- Give every Apple harness turn `bash`, `read`, and `write`, with shared CLI access for Messenger and assigned tools. Always resume and manage the saved session; remove the dedicated history tool and request classifier that could fail before replying.
- Simplify Apple instructions around performing requests with current tools, keeping new requests separate from summaries of earlier conversation.

### Fixed

- Include every Apple runtime regression suite in the macOS 27 CI checks.
- Confirm local model removal before deleting its files, and recheck bot assignments when removal is confirmed.
- Explain local model usage in a popover with direct access to each bot’s Harness settings, an updated assignment list after editing, and removal once no bots use the model.
- Keep trailing decimal zeros and use monospaced digits in model download progress to reduce label movement.
- Preserve Apple command results after a later generation fails and when resuming interrupted turns. Reserve space for native tool continuations, finish from existing results when a tool sequence fills the budget, and avoid redundant inbox checks for supplied chat messages.
- Remove instructional footer labels from the screen and window capture picker.
- Reuse a single main window when launching or reopening Noodle, preventing duplicate conversation lists while preserving separate chat windows.

### Added

- Download recommended MLX models directly from Apple Intelligence’s Local Models settings, with size and source details, progress, cancellation, and verified imports.
- Navigate the screen and window capture picker with arrow keys, keep the highlighted source in view, and press Return to preview it.

## [0.16.0] - 2026-09-15

### Added

- Open a bot’s editor from its profile, with Reply, Message, and Edit arranged in one compact action row.
- Show the active Apple model and its capabilities on macOS 27, analyze image attachments, and require a tool call for workspace tasks before allowing a final reply.
- Import and select local MLX Qwen2, Qwen3, and Llama text chat models in Harness settings on macOS 27, with private model storage and offline loading inside the restricted helper.

### Changed

- Use Apple's Foundation Models Utilities history helpers on macOS 27 to summarize Apple Intelligence workspace conversations and trim completed tool exchanges, while retaining token limits and macOS 26 support.
- Use a plus icon for the toolbar's Create menu.
- Name the Spotlight, Shortcuts, and contextual Services actions Send to Agent, with an Agent or Group picker, a Message field, and Send to Bot search keywords and invocation phrases.
- Remove bot profile button backgrounds and show vertical separators only between actions.
- Make the Local Models dialog narrower than Settings, with one short import hint, a compact model list, and a separate action footer.
- Encourage Git checkpoints in the applet skill, with the repository root above the `.noodlet` folder to keep Git metadata out of imported packages.

### Fixed

- Drag voice-message attachments from the entire control, including the waveform and padding, while keeping click-to-seek and play/pause available.
- Detect harness updates when release metadata exceeds 256 KiB, retain a 2 MiB download limit, and show update-check failures in Harness settings.
- Replace cached harness update-check errors with Checking for updates while a fresh check is running.
- Place the Official Update Guide button beside Open Terminal in harness update instructions.
- Group bot-specific harness errors and reconnecting messages below the harness details and actions, separated by a divider for every provider.
- Explain how to install the selected Xcode's missing Metal Toolchain when a local build cannot package MLX shaders.
- Show Codex connection retries as amber Reconnecting status with elapsed time and Kick in Harness settings. Recover after ten minutes without progress, preserving unfinished work and requiring a confirmed stop; pause after two unsuccessful automatic restarts.
- Build Noodle releases with the macOS 27 SDK and include MLX shaders even when the build host runs macOS 26.
- Budget Apple model context before every generation on macOS 27, including tool continuations, with bounded history and tool results, image sizing, and room for replies. Recover image chat from context-limit errors without replaying workspace actions.
- Use the canonical helper cache path for MLX shader compilation and delegate only that cache and read-only bundled resources to Apple's Metal compiler.
- Run the macOS 27 Apple harness CI checks only when the runner has a compatible OS and SDK, with an explicit skip reason on older runners.
- Fit the Tools settings list to its content, removing excess space below connection buttons while keeping long lists scrollable.
- Keep tool sign-in progress and Cancel in the action row, with the sign-in message in the existing status line to prevent layout shifts.
- Preserve the selected SDK throughout local builds, fixing Settings resizing and legacy macOS appearance after rebuilds. Reject app packages with mismatched SDK metadata.
- Accept Markdown, text, source code, and other file types dropped into conversations, including directly onto the message input.
- Keep explicit Apple harness tool requests out of the tool-free chat recovery path.
- Refocus the chat input after saving a text or region annotation in the conversation window, ready to submit the draft.

## [0.15.0] - 2026-09-14

### Added

- Drag conversation attachments and draft attachment chips into Finder, other apps, or another conversation, preserving their filenames and keeping the originals in Noodle.

### Changed

- Explain account-backed Local Mac computers and their workspace paths in the assigned-agent Computer instructions.

## [0.14.0] - 2026-09-14

### Added

- Add a concise enterprise introduction for prospective customers highlighting the benefits of native macOS integration, managed deployment, on-device AI, and connected business tools, linked from the README and documentation index.
- Cover saved annotation preview editing, repeated saves, cancellation, blank comments, failed-save retry, read-only sent notes, original-conversation routing, missing images, and current/legacy image rendering with hidden native panels.
- Cover saved general, chat, microphone, and heartbeat preferences with hidden-window tests, including native toggle and segmented-control changes, settings reopening, runtime recreation, and disconnected microphone recovery.
- Cover native bot harness/model/effort selection, model search, default choices, creation, unavailable-harness validation, and preservation of saved settings with hidden-window tests.
- Cover bot editor save, failed-save retry, blank-name validation, and cancel through native controls in hidden test windows.
- Add persistent `preferences.md` to new and existing bot workspaces, initially containing only a `# Preferences` heading. Keep usage guidance in generated `AGENTS.md`, preserve existing contents across refreshes, and load preferences alongside backstory in Apple.
- Teach assigned agents to automate the Computer desktop's visible, signed-in browser using bundled Puppeteer, hand sign-in to the user, and disconnect without closing shared tabs.
- Cover draft-safe message failures, attachment-only sends, independent voice and command sends, reaction edits, and unread persistence through the app store.
- Cover group creation, edits, deletion, participant wakeups, and conversation search through the app store with isolated workspaces.
- Cover heartbeat deadlines, busy-bot deferral, activity resets, settings changes, and relaunch persistence with an injected clock.
- Cover bot startup, workspace validation, restart stop-confirmation, shutdown, configuration changes, and session reset with isolated runtime fixtures.
- Add MCP controller regression tests for saved-account failures, bot assignment isolation, forged and replayed bridge requests, and browser sign-in validation, cancellation, and timeout recovery, without provider accounts or Keychain access.

### Fixed

- Keep complete mailbox messages readable during atomic replacement, while continuing to reject linked files. Exercise the production mailbox and composer in fixtures, and link native tests against current build outputs and bridge dependencies instead of stale object files.
- Repair native fixture startup and close inherited IPC pipes during teardown so harness restarts can release their previous sessions.
- Update runtime recovery messages and help to point to Kick in Harness settings, and align harness setup documentation with Apple Intelligence.
- Open Computer attachments with the running provider, or the neighbouring local Computer build during development, instead of an older installed copy that cannot handle reference files.
- Correct Computer skill and CLI guidance: attachments show saved previews and open the computer's normal desktop or human terminal, rather than resuming an agent's terminal session.
- Avoid overlapping Quick Look loads when opening or repeatedly clicking attachments, and keep unavailable thumbnails retryable instead of caching a generic file icon.
- Reuse the saved preset account when tool creation retries a failed workspace refresh, including after switching presets. Preserve independent accounts for separate creations and cover catalogue search, custom setup navigation, repeated clicks, cancellation, and save failures with hidden-window tests.
- Stop old voice playback and clear its error when a message's recording changes, load the replacement recording, and reset the displayed playhead immediately on replay. Cover pause/resume, seeking, completion, failures, active-message handoff, and view removal with silent playback fixtures.
- Reset reused link-preview cards when their URL changes and ignore results from the previous request. Cover shared requests, cached failures, metadata/image deadlines, cancellation, and visibility with controlled loaders and hidden views.
- Keep a new MCP connection's identity across failed workspace-refresh retries and pass the saved account, including its allocated skill name, to completion and sign-in callbacks. Cover connection validation, editing, assignments, cancellation, and retry with hidden-window tests.
- Preserve group metadata and member inbox positions when an edit cannot save every file, and retain the membership notice for a successful retry. Cover group search, membership controls, creation, validation, cancel, and failed-save retries with hidden-window tests.
- Clear cancelled harness sign-ins immediately so users can retry, and ignore retired challenges and account checks. Bind setup results to the current installation so removed or replaced harnesses cannot be restored by a late callback. Discard version results returned after cancellation.
- Cancel an unfinished capture-region drag when the image or selection mode changes, so mouse-up cannot annotate a replacement capture. Cover native capture-window close/reopen, keyboard save retries, permission recovery, and original-conversation routing.
- Keep runtime errors and recovery actions in Harness settings, removing duplicate warnings and Retry Startup buttons from Security settings.
- Add a blank line between companion headings and their paragraphs in generated `AGENTS.md` instructions.
- Reject uploads and downloads when Computer access is revoked during the final provider handshake, and withhold catalogue and transfer results from retired bot sessions after removal or restart.
- Discard annotation preparation results after close, navigation, or replacement, and prevent retired region canvases from modifying a newer draft. Report missing attachments before opening Quick Look; cover preview ownership, save retries, sent-note protection, and missing-image failures with hidden-window tests.
- Restore prior bot settings and assignments when an edit fails, and grant a newly selected harness only after saving succeeds. Remove incomplete bot creations, preserve bot access on failed deletion, and restore staged workspaces and conversations if deletion cannot update every group. Keep successful saves distinct from Messenger startup failures.
- Recheck Computer access after provider discovery and before terminal actions, retain newer discovery results over late responses, retry failed bridge-session writes, and always schedule terminal revocation after assignments are saved. Cover these races and uncertain-command delivery with controlled broker tests.
- Keep runtime startup failed when a Codex session cannot be saved, scope approvals and callbacks to their active turn and connection, and prevent late Claude stop confirmations from overwriting restarted status. Bound Codex and Claude helper startup waits; cover Codex, Claude, and ACP recovery, cancellation, permissions, and transport failures in SwiftPM.
- Make Kick explain account failures and ask before recovering a missing Grok session from conversation history. Preserve previous session references, files, settings, and unfinished work, and pause interrupted recovery until an explicit retry.
- Keep region-annotation previews the same height before and after thumbnails load, preventing transcript rows from jumping during scrolling. Add real-thumbnail and full-chat layout regressions, and make transcript fixture timeouts detect a blocked main thread.
- Clear Muse’s paused-runtime liveness after an explicit stop. Cover session resume, early turn completions, steering, staged approvals, and bounded history recovery in the default Swift test suite without a Muse account.
- Discard late share-provider results after cancellation or replacement, and give each load its own draft so older callbacks cannot append to or remove the current share.
- Prevent cancelled share composers from publishing content or recreating their drafts. Cover text/file sharing, duplicate filenames, and publication retry without opening the extension UI.
- Preserve unreadable conversation history instead of replacing it during a send. Report the failure and retain the unsent text and attachments for retry.
- Bind stop confirmations to the exact restart or access-change operation so a late confirmation cannot grant access or launch an outdated configuration during a newer transition.
- Ignore status, approval, and heartbeat callbacks from retired runtimes, keeping restarted and removed bots isolated from late process events.
- Cancel pending runtime recovery when a bot leaves the roster so delayed restarts cannot bring it back. Cover crash backoff, stable-runtime reset, wake recovery, and shutdown with controlled timers.
- Restore restricted Codex HTTPS connections with a host-prepared public certificate bundle, preserving the sandbox and Keychain restrictions. Show active Codex connection failures and retries in bot status and lifecycle logs instead of leaving the bot silently busy.
- Pause Grok bots when their saved session cannot be found, show the storage problem and recovery action, and preserve the session reference and unfinished work instead of repeatedly restarting with a sign-in warning.
- Let conversation participants target the exact Applet session returned by shared opens using the shared link, conversation, and session ID together. Document hidden rendering limits, session diagnostics, and explicit headless animation stepping in generated CLI help and agent guidance.

### Changed

- Remove the Preview menu; annotation actions remain available in Conversation and through keyboard shortcuts.
- Show saved images for Computer attachments and open the referenced computer in Noodle Computer when clicked, keeping agent assignment checks on the CLI path.
- Remove unused in-chat action approval and question forms, their pending-request queue, and sidebar indicators. Keep runtime permission replies tied to saved bot access, skip structured questions immediately without adding a replacement prompt.
- Display the Apple harness as “Apple Intelligence” in settings and harness selections.
- Store Backstory privately in `agent.json` and generate all of `AGENTS.md` without section markers, warning that edits are overwritten. Migrate existing backstories once before regeneration, preserve damaged sources for recovery, and register 0.14.0 as the migration milestone with conditional cleanup after it.
- Publish Noodle as `Noodle-arm64.zip` with a matching checksum so the website can link directly to the latest download. Preserve existing migration-release downloads and defer website deployment until its download is available.
- Skip app CI for ordinary Markdown, documentation assets, and website-only changes. Skip image builds and website deployment for README-only edits, while retaining checks for release metadata and the generated message reference.

## [0.13.0] - 2026-09-13

### Fixed

- Run sandbox and broker regressions on ordinary CI pushes as well as pull requests and releases. Require freshly built, ad-hoc signed CLI fixtures without developer credentials, include adapter session recovery checks, and cover membership revocation, cross-bot tokens, and invalid mailbox inputs.
- Make the paused-capture regression deterministic so delayed CI scheduling cannot race its simulated pause against the preview acceptance timer.
- Highlight autonomous access in orange in Security using the same regular caption weight as other settings labels, keep restricted access neutral, and move the Claude Code access requirement into a popover opened from its label.
- Isolate restricted bots from other bots’ files, raw conversation storage, and shared harness histories. Broker Messenger access by bot identity and conversation membership, copy attachments into each workspace, give cloud harnesses private credential/session stores, and prevent workspace symlinks from redirecting app-side bridge or skill writes.
- Correct the README's restricted-harness list and document how the sandbox is enforced, what it protects, and its limits around shared data, networking, tool access, and resource use.
- Keep the Applet catalogue closed when loading a conversation's noodlet attachment previews. Use a dedicated background URL so sandboxed launches preserve the request, including when the companion is already starting.
- Prevent conversation annotation updates from reattaching to a window during teardown and crashing Noodle.
- Display the bot or group name as plain title text in separate chat windows, removing the small glass capsule on macOS 26.
- Place the Heartbeat and Security bot-list scrollbars beside the rows so they no longer overlap the toggles.
- Give draft annotation and attachment chips a frosted glass background so conversation text scrolling behind them stays blurred and their labels remain readable.
- Use consistent status icons and text in Harness, Tools, and Companions settings, with green checks and labels for signed-in, ready, connected, and installed states.
- Use matching single-line chips for draft annotations and files. Show annotation comment excerpts, with the full comment and source filename available on hover and in the preview.
- Align draft annotations and attachment cards with the chat input, including while scrolling the attachment row.
- Keep attachment region annotations aligned with the preview and preserve its rounded corners. Replace the bottom banner with the same pointer-following hint used in conversations, hiding it when selection begins.
- Open noodlet attachments directly in Noodle Applet with full interaction, reusing an existing window instead of showing Quick Look’s file-information fallback. Keep the thumbnail in the conversation and update the agent skill to explain the behavior.
- Show image stacks as overlapping thumbnails with part of every picture exposed. Each picture opens its normal preview directly.
- Install the Applet skill automatically for every bot only while Noodle Applet is installed; remove its managed instructions and CLI links when the companion is removed, and restore them on reinstallation.
- Fix Runbar and build-and-launch commands failing after a successful build by keeping generated-help progress messages out of the returned application path.
- Make the capture comment divider span the preview width, removing the inset border at the image edge.
- Hide unavailable, transparent, and tiny helper-window previews from Capture. Prioritize the current display, then other desktop windows, then windows filling other displays or Spaces, with larger areas first and app/title tie-breaks. Validate previews with a short live stream, recover from temporary capture pauses, and remove sources that fail on selection until Refresh retries them. Use one Capture menu item that opens the Windows tab, with Screens available in the picker.
- Fix Apple replies repeating earlier answers or treating chat memory as a file task. Retrieve facts from original messages, preserve native tool sessions, and resume completed replies without repeating commands after interrupted delivery.
- Give Apple chat a bounded excerpt of recent user messages, limit history retrieval across each turn, and recover chat context overflow with one tool-free attempt from retrieved messages. Avoid suggesting that a short question caused the harness to fill its context.

### Added

- Add restricted sandbox support for Muse Code, with optional autonomous access. Keep restricted Muse sessions and runtime files inside the bot workspace while using its existing login and preserving once-only staged tool approvals.
- Add restricted filesystem sandboxes for FX and Grok Build, with optional autonomous access in Security. Permit workspace files, Messenger replies, and the selected harness's account/session storage while protecting bot configuration, Noodle runtime state, unrelated files, and harness installations.
- Open any bot chat or group in a separate window from the sidebar. Keep messages, drafts, attachments, and conversation details synchronized while browsing and scrolling independently.
- Add bug report and feature request forms, and require before and after screenshots when reviewing visual pull requests.
- Press Backspace (⌫) in a live or loading capture preview to return to the window or screen picker. Keep Backspace available for editing annotation comments.
- Annotate selected conversation text with ⌘⇧A or a region of the Noodle window with ⌘⇧R, adding comments and source context to the message draft. Both actions are available in the Conversation menu. Select regions inside the existing window with a hint that follows the pointer and disappears when selection begins.
- Attach live noodlets using `noodlet://UUID` bookmarks. Open their live creations on click, and let conversation participants use the shared creation through the Applet CLI.
- Choose Wrap, Vertical, or Stack for images in Settings → Chat. Wrap is the default and fits previews across each message before starting another row; Vertical keeps the original layout, and Stack overlaps the pictures while keeping each one directly previewable.
- Document noodlet window styles, sizing and frame restoration, native web requests without browser CORS, and Finder Quick Look for agents.
- Add Noodle Applet as a companion, with a managed noodlet creation skill and authenticated CLI access for bots to build, run, inspect, capture, and share their creations.
- Add a minimal black Noodle website with a product screenshot and a single download action, automatic GitHub Pages deployment for website changes on main, and custom domain setup instructions.
- Open Capture with ⌘⇧S, defaulting to Windows or focusing an existing preview without losing annotations. Show the shortcut in the existing attachment menu and allow customization in Settings → Keybindings.
- Add a Companions tab immediately before Update in Settings, showing installed companion app versions and offering an install link for missing apps, starting with Noodle Computer.
- Capture screens and app windows from the attachment menu with thumbnail selection and a live preview. Include windows across all displays and Spaces, including full-screen apps, with a compact, resizable preview utility available across Spaces and a single close control. Capture a plain PNG or freeze the displayed frame with the annotation shortcut, mark a region, and add a comment before adding it to the message draft.
- Add an experimental bundled Apple harness using the on-device Apple Intelligence model. Discover models through the helper, with one Default model initially; support reading and writing files, bounded shell commands, and Messenger replies through a separate restricted sandbox or the bot's explicitly enabled autonomous access.

### Changed

- Remove the Open in New Window button from the chat toolbar; the action remains available in the sidebar context menu.
- Dissolve between conversations without a blank flash, preserving the text editor and keyboard focus while switching drafts and voice recorders, and respecting Reduce Motion.
- Link Noodle Applet's download and documentation from the main README.
- Move Tools immediately after Security in Settings.
- Shorten the generated bot name options in General settings to “Real” and “Playful”.
- Display harness installation and update commands in a distinct inset box with larger monospaced text and an inline copy button.
- Describe the Applet skill explicitly as creative coding for utilities, games, interactive websites, prototypes, examples, and demos.
- Align Noodle Applet with Noodle Computer's native interface, settings, and menus; add Applet to the shared signed update and release pipeline.
- Put Codex first and Apple last in harness lists. Default new bots to the first available harness, using Apple when it is the only option, and warn that Apple is experimental and may be slow or unreliable.
- Show “Local” instead of the bundled executable path for the Apple harness in Settings, and shorten its availability status to “Ready”.
- Explain Apple’s experimental status in a wider, comfortably padded popover opened from its label, removing the repeated warning text from Harness settings.
- Keep each bot's identity and configuration in a copyable agent package, with separate working files and Noodle-managed runtime state. Automatically migrate existing workspaces before starting bots, preserving memory, skills, inbox positions, and session recovery state; interrupted migrations resume without overwriting files.
- Run restricted Codex processes in a dedicated filesystem sandbox that protects agent configuration and runtime state while allowing workspace files and Messenger replies. Store autonomous harness authorizations separately so changing or copying a bot's harness configuration cannot grant broader access.
- Preserve required migration releases in signed update feeds and require later releases to pass through them. Declare 0.13.0 as the first storage migration milestone and start update checks only after storage is ready.

## [0.12.1] - 2026-09-12

### Fixed

- Smooth the live recording waveform with continuous scrolling and gently appearing bars, respecting Reduce Motion.
- Recover automatically when microphone configuration changes interrupt audio startup or recording, and stop misreporting interrupted capture as a microphone settings problem.
- Prevent voice recording from getting stuck or crashing when the microphone format changes during startup. Use the current hardware format, convert captured buffers separately, report audio setup failures safely, and ignore cancelled startup work.
- Require the exact configured voice shortcut so extra modifiers cannot accidentally start or stop recording.
- Remove the fixed “1” badge from annotation region selections, leaving the orange outline and highlight.
- Keep the crosshair visible throughout annotation region selection despite delayed Quick Look cursor updates, and restore the normal cursor when commenting or cancelling.

## [0.12.0] - 2026-09-12

### Fixed

- Guide users with no installed harness from the empty chat area straight to Harness settings.
- Keep late automatic message-delivery decisions queued after their deadline, even when the timeout callback is delayed, and skip context loading for cancelled routing work.
- Size Keybindings settings to its contents, removing the empty space above Restore Defaults.
- Keep Space in the annotation comment editor instead of reopening the attachment and cancelling the popup, including image and 3D-model region annotations.
- Cancel active and queued MCP work on disconnect or caller cancellation, enforce request deadlines during queue waits and token refresh, and reject late sign-in callbacks.
- Make submitted annotation previews read-only. Remove Edit Comment and Save to Draft from sent notes, revoke editing in an open preview on submission, and reject later edits without creating a copy.
- Stop Grok and Muse inspection promptly when output closes, ignore unsolicited replies, and reject malformed responses instead of reporting misleading account or model status.
- Publish Computer CLI bridge messages only after their JSON is complete, preventing intermittent empty-response failures during file transfers and other commands.
- Let Quick Look finish its native close without requesting a second hide or bringing the preview forward from a delayed callback.
- Preserve consumed annotation keyboard events at the AppKit monitor boundary so Escape cancels the comment without also closing and flashing Quick Look. Save and Cancel return focus to the source attachment; holding Escape dismisses only the annotation, and a separate press can close the preview.
- Show bot runtime failures under the affected harness in Settings, with status details on sidebar avatars and a separate Kick action in failed bots' sidebar menus. Recognize Grok Build's exhausted usage allowance and pause automatic reconnect retries while preserving unfinished work.
- Keep ordinary attachments and annotations openable after closing a preview, switching conversations and returning, with one preview owner per chat window. Anchor annotation popovers at the pointer or the last selection point when invoked from the menu. Remove the redundant “Preview annotation” caption from annotation cards.
- Return sends and Escape discards voice recordings even when keyboard focus stays outside the recording bar after ⌘⇧D.
- Place sidebar unread dots in the left padding with a small gap before the avatar, keeping read and unread conversations aligned without excess indentation.
- Keep the chat cursor visible when typing beyond the input's six-line height limit, including after manual scrolling. Isolate height measurement from the live editor and limit it to six lines to reduce typing work for long drafts.

### Added

- Run message-delivery routing regressions in the default Swift suite with fake runtimes and classifiers, covering cancellation, deadlines, stale results, settings changes, and isolation between bots without harnesses or Apple Intelligence.
- Show an update notice in Noodle's computer picker when Noodle Computer needs updating for file transfers, with an action to open the app and automatic dismissal after compatibility checks detect the update.
- Add Settings → Keybindings immediately before Update, with a direct list of command descriptions and custom shortcuts for annotations, conversation search, bot/group creation, and voice recording. Changes update menus and hints immediately, persist across launches, and support clearing, per-command reset, and Restore Defaults with conflict checks.
- Cover MCP cancellation, disconnect, timeout, and sign-in races with controlled local HTTP fixtures and synthetic credentials; no accounts, browser sign-in, or Keychain access are required.
- Test Grok and Muse inspection with isolated local process fixtures in the default Swift suite, without installed harnesses, provider logins, or network requests.
- Transfer files directly between a bot's workspace and its assigned Computer with CLI `upload` and `download`, including binary files up to 8 GiB, assignment checks, and protection against overwriting existing files.
- Add broker regression tests for interrupted file transfers, revocation during a transfer, concurrent agents, invalid provider responses, and forged requests.
- Add regression tests for MCP HTTP redirects, response limits and cancellation, plus FX account/model inspection failures. Verify redirect blocking through URLSession and distinguish rejected icon responses from fallback artwork. Publish Noodle coverage summaries and downloadable reports in CI.
- Add regression tests for saved harness status, MCP icon validation, version probes, and attachment import failures.
- Edit unsent annotation comments from the preview. Draft notes update in place; submitted annotations are read-only.
- Annotate attachments in native Quick Look with ⌘⇧A for selected text or ⌘⇧R for a visual region. Save returns focus to the preview and adds a durable, clickable annotation attachment to the conversation draft. Text notes use plain text; visual notes use marked PNGs with comments and source metadata visible through the CLI. Composer and transcript attachments open a Quick Look-style annotation viewer with a compact translucent frame and a separate comment strip.
- Choose Automatic, Send immediately, or Queue message delivery in Chat settings. Automatic is the default and uses on-device Apple Intelligence to recognize urgent messages and changes to ongoing work, falling back to queueing when unavailable. Immediate delivery steers Codex and Muse, and interrupts Claude Code, FX, and Grok before checking the inbox.
- Start and stop voice recording in the active chat with ⌘⇧D, also shown in the Conversation menu and microphone tooltip. Stopping keeps the recording for review; Return sends and Escape discards.
- Add a code of conduct for the Noodle community.
- Add README badges for macOS, Swift, persistent agents, and individual or team work.
- Add a contributing guide for issues, development, and pull requests.
- Add a security notice covering agent access, privacy, and shared computers.
- Apache 2.0 license and copyright notice for Petko D. Petkov (pdp).

### Changed

- Cap the bot groups in Heartbeat and Security settings and scroll long lists within them, keeping controls and explanatory text visible. Resolve their height in the first layout pass to avoid a second resize when opening the tabs.
- Place Add Tools and Check Again in bottom footers with dividers in Tools and Harness settings, matching Keybindings.
- Move message delivery, microphone, @ menu descriptions, and link preview timeout into a new Chat settings tab. General now contains bot naming and the keep-awake option.
- Separate current group members from other agents in the composer’s @ menu.
- Document local web URL sharing from assigned computers.
- Organize the README documentation links as a list.
- Focus the READMEs and guides on getting work done with individual agents and teams; remove unnecessary detail and correct outdated instructions.

## [0.11.2] - 2026-09-11

### Changed

- Add a screenshot gallery to the Noodle README.
- Clarify the README opening and download descriptions, describe Noodle Computer as computers for your AI agents, replace em dashes with colons, and keep system requirements in Getting started.
- Share background import, presets, transitions and animated playback with Noodle Computer so both apps support the same media formats and behavior.

## [0.11.1] - 2026-09-11

### Fixed

- Computer web previews keep their loading message visible until the page finishes loading, then fade in smoothly to avoid startup flashing. Reduce Motion skips the fade.

### Changed

- Unread conversations show a blue dot centered beside the avatar, like Messages. The Dock icon shows the unread conversation count and clears when all conversations are read.
- Request notification badge permission and restore the Dock count after launch and authorization so existing unread conversations appear on the icon.
- Harness capabilities now determine bot access: Claude Code, FX, Grok Build and Muse Code always use autonomous access, overriding old restricted settings. Their Security switches stay on and disabled; creation explains the requirement, and startup errors appear inside the affected bot's row. Codex retains its configurable access setting.
- Upgrade release workflow actions to Node.js 24 versions, removing Node.js 20 deprecation warnings during preparation, publication and recovery.
- Require successful publication of every selected product before a release workflow can report success, including when GitHub skips a publication job.
- Scope release tests by product and run independent suites concurrently: Noodle-only releases skip Computer compilation, and image-only releases skip app compilation. Computer releases retain Noodle integration coverage.
- Fix image publication being skipped through an unchanged product’s job, and add recovery from verified release artifacts without rebuilding or moving tags.
- Release automation reads the three VERSION files on main, checks and prepares every selected product before minting derived tags, then publishes the verified app archives and images. Manual tagging is no longer required.
- README download links open the latest Noodle and Noodle Computer release pages, with installation instructions, so they stay current across releases.
- Add a prominent Download section for Noodle and Noodle Computer above the README feature list, with separate requirements and getting-started instructions.

## [0.11.0] - 2026-09-10

### Fixed

- Clicking empty padding near the chat input's rounded edges focuses the editor; text selection, microphone and send controls keep their normal behavior.
- Live voice recording shows fixed-width scrolling waveform bars on a consistent time scale, with clearer quiet-speech levels instead of progressively shrinking dashes. Saved audio keeps its full-recording overview.
- Voice recording keeps the normal composer height and glass style. General settings now offers a microphone selector; silent input is called out in the recording bar, and waveform metering handles integer PCM audio as well as floating-point samples.
- Group editor Members and Description headings use the same size and weight.
- Removed the explanatory media-format footer from the background editor; progress and errors remain visible when needed.
- Bot sidebar menus show Edit Bot, Change Background, then a separator before Show Workspace in Finder.
- Icon and background editors use matching button bezels, heights and equal widths for image selection and creation, without the chooser's extra left gap. Background swatches fill the preview width and idle progress no longer reserves empty space beside the buttons. Background Cancel and Apply use the same plain text style as other dialog headers.
- Muse no longer endlessly restarts a failed turn. Incompatible private model context gets one fresh-session recovery with old session IDs and chat history preserved; other terminal failures remain visible until Retry Startup. Model changes start new native context instead of replaying route-specific reasoning.
- Muse's existing saved login is now detected, including Keychain-backed accounts. Uncertain checks show an unknown status instead of misleading sign-in instructions; credentials never reach Settings.

### Added

- Noodle Computer integration with shared computer assignments across bots, generated CLI skills, and quiet provider discovery/startup without requiring the Computer window to be open.
- Interactive terminal and desktop attachment cards with Quick Look-style previews, remembered window geometry, and native-framebuffer thumbnails that avoid browser letterboxing and stretching.
- Computer setup and unavailable previews offer the public Computer download flow. Capability checks explain incompatible app versions; missing apps, removed computers and revoked assignments remain explicit recoverable states.
- Record voice messages from the composer on supported macOS 26 Macs, with a live waveform, on-device Apple transcription, Return to send and Escape to discard. Unsent recordings stay with their conversation; failed transcription offers retry or explicit audio-only sending. Chats show a compact audio player, with transcripts available from the context menu. Microphone access is requested only when recording is started.
- Voice-message attachments preserve audio with optional transcript, duration and waveform metadata, including transcript delivery to all harnesses without duplicating the spoken text in the message body.
- Muse Code harness with a theme-aware Meta mark, native-install detection, live MSP model catalogue and reasoning effort, terminal sign-in guidance, version checks, persistent sessions and interrupted-work recovery. Requires explicit per-bot autonomous access; the signed native binary is verified without executing its self-updating launcher.

## [0.10.1] - 2026-09-09

### Added

- Pipedream in the Tools catalogue, with its public MCP endpoint, bundled icon, editable description and account-aware instructions. OAuth discovery accepts a canonical root resource on the same HTTPS origin without changing the MCP endpoint or allowing cross-origin resource substitutions.

### Fixed

- Centered the General, Harness and Tools tabs in both New Bot and Edit Bot dialogs.
- Grok Build recognizes versioned binaries beside its native launcher, while preserving xAI signature verification. FX and Grok signature failures now include the underlying macOS error and failing check instead of an opaque warning.
- MCP credential storage uses Keychain's default calling-app access controls instead of deprecated access-list construction APIs. Existing Keychain items and sign-ins remain in place; token refresh preserves their access controls.
- Install and Relaunch proceeds through Sparkle without waiting for agent status, chat drafts, attachments, or open editors. Removed the silent restart postponement and quit veto; harness shutdown and recovery are unchanged.

## [0.10.0] - 2026-09-09

### Added

- The tool picker offers New Tool beside Done, a searchable catalogue of 35 browser-sign-in MCP services with bundled icons, and a Custom MCP form. Presets add in one step with editable default descriptions and instructions. New connections are selected in the current bot draft; saving that bot still controls assignment. The catalogue separates tool types from MCP-specific setup so other tool types can be added later.
- Built-in remote MCP connections with native OAuth sign-in, separate credentials for multiple accounts on the same server, and add/remove assignment in bot editors. Assigned bots receive generated skills and a bundled Swift CLI; Noodle holds the credentials and brokers tool calls independently of the selected harness. Server-provided icons are best-effort, with a native fallback.
- Messenger `--attach` accepts local paths, `file:///` URLs and public HTTP/HTTPS links. Links use the existing native attachment preview and Quick Look interaction, and are delivered to agents with a structured URL; local file previews remain unchanged.
- The background file picker accepts muted, looping MP4/M4V/MOV videos and HEIC wallpapers. Multi-image HEIC files cycle through their frames with gentle fades; single-image HEIC stays still. Playback pauses when the window is hidden or Reduce Motion is enabled, and imported files are retained inside Noodle.
- The isolated Chat Feature Tests window includes an editable Markdown source and live chat-renderer preview, alongside its existing chat controls.
- Harness Settings shows installed versions for Codex, Claude Code, FX and Grok Build, checks for newer public releases, and flags missing command support separately as **Update required**. Provider-specific update instructions are available without automatic installation; version checks are bounded, cached and read-only.
- The composer’s + button opens a native menu with **Attach File…** and **Choose Photo…** from the system Photos picker. Selected photos stay in the originating chat’s draft; normal paste remains unchanged, without a separate paste menu item.
- Attached-image background changes ask for confirmation. Direct-chat images also offer **Use as Icon**, with confirmation before changing the bot's icon throughout Noodle.
- Right-click an attached image from anyone in a DM or group to use it as that conversation's background. The original attachment stays unchanged.
- Bot avatars in direct messages (including the chat header) open an informational profile with name, enlarged avatar and public description. Hover tooltips match group avatars; DM profiles omit the group reply and direct-message actions.
- Grok Build harness with a theme-aware vector icon, existing-login detection, live model and reasoning-effort discovery, persistent ACP sessions, Messenger replies and interrupted-work recovery. Requires explicit per-bot autonomous access; installation and terminal sign-in guidance are included.
- General settings now offers a link-preview timeout (5–30 seconds, default 10), covering both metadata and thumbnail loading.
- Experimental Vercel FX harness with a native template icon, official installation guidance, existing-account detection, Vercel sign-in, live model discovery, persistent ACP sessions, Messenger wake events and interrupted-work recovery. FX requires explicit autonomous access. Its safety-review failure currently blocks live Messenger round-trip verification; held tool execution is reported as a failure, not readiness.

### Fixed

- Generated MCP skills use readable names and simple skill-local commands without account UUIDs. Existing skills migrate automatically; Noodle still checks the bot's session and current connection assignment before dispatching calls.
- The Add Tools button sits inside a full-width rounded settings group, matching the other Settings action rows.
- MCP connections are labeled “Tools” in Settings and bot editors, with matching buttons, forms and help text. The protocol and saved connections are unchanged.
- The empty group-members area opens the Add Bots picker when clicked. Bot editor tabs and configuration headings use “Harness” consistently.
- Conversation reading positions survive app relaunches and restore by message identity, with a safe latest-message fallback if the saved message was removed. Initial transcript positioning targets real rows after loading instead of an estimated blank scroll extent.
- Bot and group editor Delete buttons use AppKit's subdued red destructive appearance rather than a bright-red fill or neutral SwiftUI button. Labels omit ellipses; confirmation dialogs are unchanged.
- Returning from MCP browser sign-in reuses the existing chat window and restores focus to the Settings window that started the connection, rather than opening a second chat window.
- Bot editors use General, Harness and Tools tabs with content-fitted, animated sheet resizing. Draft settings survive tab changes.
- MCP settings and connection forms are more compact, with a rounded instructions editor. MCP sign-in opens in the normal default browser with access to existing profiles and extensions; validated app callbacks, PKCE and sign-in timeouts remain enforced.
- Updated Grok Build installations are recognized when the official launcher points to a versioned download. The native installation location and xAI code-signature checks remain enforced.
- Resizing the conversation window anchors the message being read as text reflows, instead of retaining a pixel offset that can jump to different content. Chats already at the bottom continue following the latest message.
- Shift+Tab from the chat input returns focus directly to the selected sidebar conversation, preserving the draft and allowing Up/Down navigation to resume.
- Switching conversations keeps keyboard focus in the sidebar for Up/Down navigation. Tab from the conversation list jumps directly to the chat input, without changing search, menu or modified-key navigation.
- Empty and one-line chat drafts have identical composer heights, preventing the conversation from jumping when typing the first character or clearing the input. Additional lines still expand the composer normally.
- The main conversation shows its native vertical scrollbar according to macOS scroll-bar preferences, with clearance above the overlaid composer. Message layout, saved scroll positions and follow-latest behaviour are unchanged.
- Long chat drafts now have native trackpad scrolling and an automatically hiding scrollbar within the existing six-line composer. Pasting stays plain text; Enter sends, Shift+Enter adds a line, and native undo and bot-name completion are preserved.
- Harness update instructions only appear when a newer version is confirmed. Failed version checks no longer add an inline error label to Settings.
- Bot and group names use single-line fields with validation against multiline or oversized pasted text. Existing malformed names can no longer expand the chat header or empty-message placeholder; descriptions, backstories and messages remain multiline.
- Shift+Enter inserts a new line in the chat input; Enter continues to send. Native text editing, undo and bot-name menu navigation are preserved.
- Harness Settings remembers confirmed installation and sign-in status across launches and keeps it visible during Check Again. Incomplete discovery no longer flashes “Not installed”; cached status is display-only and never authorizes harness execution.
- The attachment menu offers **Use as Background** only for recognized images, not documents with Quick Look thumbnails; the menu label is shorter.
- Switching chats preserves each conversation's unsent text and queued attachments for the current app session. Sending clears only that conversation's draft, and automatic update restarts wait for drafts in all chats.
- Recognized FX transport failures now explain interrupted model connections and how to resume, without echoing private provider errors or incorrectly implying a lost login.
- Link previews stop loading when a site has no image, an image fails, or the total deadline expires. Failed previews stay clickable, cache their fallback, cancel outstanding work, and ignore late callbacks.
- Model search disables autocorrection while preserving the original plain SwiftUI field and rounded search-bar appearance.
- The Agent Host joins the app's login security session so FX can access its existing Keychain login instead of incorrectly asking signed-in users to authenticate again.
- The Help menu's **Noodle Help** item opens the project's GitHub page in the default browser.
- Codex and Claude bots persist unfinished turns before dispatch and receive a recovery wake after Noodle restarts, including force-quits. Completed and idle bots are not woken just because the app reopened.

### Changed

- Removed the Dev Settings tab; runtime diagnostics remain in internal test tools.
- Settings tabs use the singular labels **Harness** and **Update**.
- New bots default to restricted access; existing bots retain their access settings. Autonomous access remains an explicit per-bot option in Security, required by the current Claude Code harness.

## [0.9.0] - 2026-09-08

### Added

- The `@` menu shows dimmed public bot descriptions by default, with ellipses for long descriptions and a General setting to turn them off.
- Click a bot's avatar in a group message to see its public profile, address it by name in the composer, or open its direct conversation.
- Type `@` in the chat composer to open a native macOS bot-name menu with system styling, keyboard navigation and type-to-select. Choose a name with Return or a click to insert plain text.
- Privacy-safe runtime lifecycle and inbox-read logs in debug and release builds, with wake correlation IDs and extra debug-only notification diagnostics.
- A shared message/event catalogue generates agent guidance, Messenger help, and the message reference, with build and test checks for documentation drift.
- First-class Claude Code harness support with crisp vector Claude Code and Codex marks, native-install discovery, isolated account setup, standard Fable, Opus, Sonnet, and Haiku choices, effort controls, persistent stream-json sessions, supervised recovery, and Messenger-based conversations.
- An opt-in General setting that prevents automatic Mac sleep only while at least one agent is working.
- Supervised agent runtimes that restart after unexpected Codex exits or Mac wake, use bounded retry backoff, and safely resume interrupted work.
- Native link previews for safe public web links, with compact cards, lazy loading, and inline image previews.
- Public bot descriptions, group membership notices, and a Messenger roster command that reports each participant's name, description, and conversation-local activity without exposing private backstories.
- Public group descriptions that are editable, searchable, visible in the conversation, and supplied to every member as shared context. Description changes notify the group.

### Changed

- Bot startup instructions now point to the Messenger skill instead of repeating its full guidance, reducing redundant agent context while preserving backstories.
- Autonomous harness launch now validates either OpenAI's signed Codex package or Anthropic's signed Claude Code native install and maps provider settings to fixed commands without exposing an arbitrary execution endpoint.
- Long conversations keep transcript loading off the main thread, reuse parsed Markdown, virtualize off-screen messages, defer attachment thumbnails until visible, batch scroll-position updates, and use indexed attachment lookups to reduce typing and scrolling stalls.
- Sidebar message previews now show clean plain text without displaying Markdown syntax.
- Link and attachment previews use compact, top-leading layouts and repair incorrectly labelled image attachments when possible.

### Fixed

- Release packaging validates the same seven-key sandbox policy as the smoke tests, including Claude Code's exact read-only executable paths.
- Transcript geometry updates no longer feed back into scroll-to-bottom commands; short conversations are correctly treated as fully visible with titlebar insets.
- The name menu uses the same avatars as the sidebar, including generated colours and symbols as well as uploaded portraits.
- Bot profiles dismiss when clicking outside or switching away from the app; the native name menu uses circular avatars and a comfortable minimum width.
- Bot workspace bootstrap exposes shared skills through Claude Code's native `.claude/skills` discovery path, preserving existing Claude settings and native skills.
- Editor sheets resize in both directions as their content changes, avoiding gaps and clipped headers; large group membership grids scroll within a bounded height.
- Claude bots recover from explicitly missing saved sessions instead of endlessly restarting; new session IDs are saved only after Claude confirms startup, and unrelated failures preserve existing session pointers.
- Inbox-read diagnostics are relayed by Noodle when sandboxed Messenger commands cannot reach macOS logging, including successful empty checks and read failures.
- The application-menu update command remains responsive after Sparkle enables update checks.
- Harness icons use transparent vector templates that inherit native foreground styling alongside system symbols; Codex path rendering no longer clips on macOS.

## [0.8.0] - 2026-09-07

### Added

- Persistent last-heartbeat information for every bot.
- Stable, human-readable names for the Codex sessions created by Noodle agents.
- A real product screenshot and a download-focused project README.

### Changed

- Local development builds now use isolated data by default, with an explicit production-data build mode when shared state is required.
- Agent access is autonomous by default, while per-bot restrictions remain available.
- Groups can be renamed without changing their identifiers, membership, or history.
- Messages render inline Markdown, and the chat composer uses a Liquid Glass treatment.
- Conversations scroll beneath the composer and fade beneath the window toolbar.
- The redundant workspace button was removed from conversation headers; workspace access remains in the sidebar context menu.

### Fixed

- Heartbeat idleness survives app relaunches instead of restarting whenever Noodle opens.
- Chat bubble styling, unread indicators, transcript fades, and bottom-edge scrolling remain legible across conversation backgrounds.

## [0.7.0] - 2026-09-07

### Added

- Guided Codex installation and sign-in setup with clearer runtime and model selection.
- Configurable bot-name styles, defaulting to conventional real names.
- File and Image Playground artwork for bot icons, plus generated conversation backgrounds.
- Continuous spelling assistance in the chat composer and bot editor.
- Improved single-member group presentation and heartbeat interval controls.

### Changed

- Settings and modal sheets fit their content and keep dynamically changing controls stable.
- Bot creation and editing use simpler, provider-neutral language and controls.

### Fixed

- Extended agents resolve the correct application container and validate the official Codex installation correctly.
- Bot icon generation avoids unwanted personalization and no longer requires seed text.

## [0.6.0] - 2026-09-06

### Added

- Configurable, independent inactivity heartbeats for persistent agents.
- Optional extended agent access through a separately signed host, with per-bot security controls.
- Single-bot groups and a searchable avatar-based membership picker.
- Durable Messenger chat effects, including foreground confetti with replay and reduced-motion support.
- Recovery for unread notifications and inbox cursors stored outside managed skill files.

### Changed

- SuperBot was renamed to Noodle across the app, modules, bundle identifiers, documentation, release pipeline, and artwork.
- Settings were reorganized and runtime diagnostics moved into a debug-only developer tab.

### Security

- Extended access requires the trusted Codex installation and is isolated in a hardened helper rather than widening the main app sandbox.
- Confirmation-only tool requests gained explicit consent handling.

## [0.5.0] - 2026-09-05

### Added

- Signed in-app updates through Sparkle, including automatic checks and optional automatic installation.
- Signed update feeds and checksums published with every GitHub release.

### Changed

- Update relaunches wait until active agents, drafts, attachments, editors, and shared-item deliveries are safe to interrupt.

### Security

- The updater bootstrap validates signed archives and integrates with the notarized release pipeline.

## [0.4.0] - 2026-09-05

### Added

- Native attachment paste, browser drag-and-drop, and context-menu copying.
- Message reactions for users and agents, including named reaction history through Messenger.
- A native Settings window showing detected agent harnesses.
- A sandboxed macOS Share extension and Services-based sharing composer.
- Private per-conversation backgrounds for both bots and groups, including Photos Library import.
- Group editing from sidebar context menus.

### Fixed

- Agent startup I/O and large history decoding no longer block the interface.
- Conversation scroll positions restore without delayed jumps or cumulative drift.
- Transcript fades and background transitions remain correctly layered around the toolbar and messages.

## [0.3.0] - 2026-09-05

### Added

- The first native macOS release, originally named SuperBot, with persistent direct and group conversations.
- Long-running Codex agents with stable private workspaces, editable backstories, model settings, and durable conversation history.
- The agent-local Messenger command for named message delivery, group communication, and file attachments.
- Native bot icons and avatars, inline attachment thumbnails, Quick Look previews, and drag-and-drop attachments.
- Background reply notifications, unread conversation indicators, and Spotlight/Shortcuts quick-send actions.
- Group membership editing and confirmed deletion for bots and groups.

### Security

- Signed and notarized macOS packaging with a dedicated Developer ID identity.
- Sandboxed messaging and explicit attachment paths for agent file access.

[Unreleased]: https://github.com/pdparchitect/noodle/compare/v0.18.1...HEAD
[0.18.1]: https://github.com/pdparchitect/noodle/compare/v0.18.0...v0.18.1
[0.15.0]: https://github.com/pdparchitect/noodle/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/pdparchitect/noodle/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/pdparchitect/noodle/compare/v0.12.1...v0.13.0
[0.12.1]: https://github.com/pdparchitect/noodle/compare/v0.12.0...v0.12.1
[0.12.0]: https://github.com/pdparchitect/noodle/compare/v0.11.2...v0.12.0
[0.9.0]: https://github.com/pdparchitect/noodle/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/pdparchitect/noodle/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/pdparchitect/noodle/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/pdparchitect/noodle/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/pdparchitect/noodle/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/pdparchitect/noodle/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/pdparchitect/noodle/releases/tag/v0.3.0
