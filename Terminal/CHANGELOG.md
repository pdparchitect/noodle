# Changelog

## [Unreleased]

## [0.11.1] - 2027-01-02

### Changed

- Updated the Hub connection code shared with the other apps.

## [0.11.0] - 2027-01-02

### Added

- Use `/react` to choose a paragraph or file in a message. Its reactions appear directly below it.

### Fixed

- Reactions on older messages now catch up when you reconnect to your Hub.

## [0.10.0] - 2027-01-01

### Added

- The terminal can find your Hub after its internet address changes, when the Hub allows it. The address is encrypted for your device and goes through Noodle Push.

## [0.9.1] - 2027-01-01

### Changed

- Updated the Hub connection code shared with the other apps.
- The terminal looks for another way to the Hub when the current one stops answering.

## [0.9.0] - 2027-01-01

### Added

- Activity shows the running harness, its reported model and any temporary login above the log.

### Changed

- Updated the Hub connection code to recognise controller support in Library listings.

## [0.8.0] - 2026-12-31

### Added

- Type `:sm` in a message to choose an emoji, or type `:smile:` to insert 😄. Control-Z undoes the change.
- Press Control-R to review a bot’s pending calls. Check the decoded values and original input, then scroll to the end to approve. You can decline at any time.
- Drop files into a message or paste a screenshot with `/paste`. Review the attachments and press Return to send them with your text. Changing conversations removes the attachments and keeps your text.
- Terminal can tell you about a newer version when you quit. Use `--no-update-check` to skip it.
- Run `noodle --version` to see the Terminal version, build date and commit.

## [0.7.0] - 2026-12-31

### Changed

- Share files and secrets with `/private` for one use, one hour or one day. You can still remove them early.

## [0.6.1] - 2026-12-31

### Fixed

- Something you share privately is shared once, also when the connection drops and you try again.

## [0.6.0] - 2026-12-30

### Added

- `/private` shares files and secrets with your own bot without putting them in the conversation, answers what the bot asks for, and removes what you shared.

## [0.5.3] - 2026-12-26

### Changed

- A bot made here gets one of Noodle’s drawn faces from a Hub or Mac that gives them, instead of keeping the default sparkles icon on people’s other devices.

## [0.5.2] - 2026-12-23

### Changed

- Choosing a bot’s harness shows every harness’s profile, Default for a harness’s own login, once the Hub lends any under a named profile. Before, only the named profiles showed one.

## [0.5.1] - 2026-12-16

### Fixed

- On a Mac, when a Hub refuses a connection, Noodle Terminal now waits longer between tries instead of retrying every second.

## [0.5.0] - 2026-12-14

### Added

- `/activity` lists what one of your bots is doing on its Hub, newest first, as it happens, on a Hub that offers it. Return copies a line.

### Fixed

- On Windows, a file from a message that cannot be marked as downloaded, such as a read-only file or one on a FAT32 drive, is still saved instead of failing.

## [0.4.3] - 2026-12-12

### Fixed

- On a Mac, files you open or save from a message are marked as downloaded, so macOS checks them before they run, as it does for files from a web browser.

## [0.4.2] - 2026-12-05

### Fixed

- Saving a Hub file now waits for the download to finish before choosing its name. Windows also picks a free name when another file already exists. An interrupted save leaves other files in the Downloads folder intact.
- Hub attachment uploads stop with an error if the source file shrinks. Downloads report an error if the bytes received do not match the promised file size.

## [0.4.1] - 2026-12-04

### Changed

- The Linux `noodle` command includes its connection library, so you can copy the executable on its own.
- Linux and Windows Hub connections prefer hybrid post-quantum key exchange while remaining compatible with older Hubs.
- Updated Linux and Windows peers authenticate each other with ML-DSA-65 and select P-256 for older apps during migration. Once a pairing authenticates with ML-DSA-65, subsequent connections require the same post-quantum key.

## [0.4.0] - 2026-12-01

### Changed

- Slash commands are singular: `/bot`, `/group`, `/member`, `/tool`, `/computer`, `/browser`, `/hub` and `/user`.

### Fixed

- In a group, a bot one of your devices runs, such as one on your Mac, speaks under its own name instead of the group's, and a bot that has left the group shows as a deleted bot.
- Terminal refuses to open more kinds of attachment that could run, such as JavaScript, HTML applications and compiled help files, and shows them in their folder instead. On Windows it also refuses the types Windows itself counts as unsafe.

## [0.3.1] - 2026-11-30

### Changed

- The line between days is fainter than the day's name, so "Today" stands out from it.
- The message field and the chosen row in lists are marked with a bolder `❯`.

### Fixed

- A message written with Windows line endings shows its headings, lists, quotes and code blocks line by line, as other messages do.
- Terminal marks downloaded attachments as coming from the internet on Mac and Windows. Opening an executable attachment shows it in its folder.

## [0.3.0] - 2026-11-28

### Changed

- Noodle Terminal is redesigned and much faster: typing, scrolling and opening lists respond at once and send a fraction of what they did to the terminal. One conversation fills the window, with the message field under it and a status line saying where you are, who's unread and whether the Hub is connected.
- Everything is a slash command now, in place of the side list, the boxes and the Control-K palette: type `/` to see them, `/` and a name to go to a bot or group, and `/help` for the full list. Up chooses a message for commands such as `/copy`, `/react`, `/open` and `/save`, and making or editing a bot or group asks one thing at a time in the message field.
- Messages show a line between days, and links show where they go.

### Removed

- Bots', groups' and messages' pictures are no longer drawn in the terminal. Files are listed under their message, and `/open` opens them.

## [0.2.0] - 2026-11-27

### Added

- Noodle Terminal for Windows, on arm64 and x86_64: the same chats as on the Mac and Linux, in Windows Terminal. Download it as a ZIP holding `noodle.exe` with everything it needs, msquic and the Swift runtime included, linked from the Noodle README. Hubs are kept in your local app data, links and files open with the apps Windows chooses for them, and copying uses the terminal's own clipboard.

### Changed

- When a link or file opened from the command palette cannot be opened, the line at the bottom says why instead of nothing happening.
- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

### Fixed

- An invitation link or code that picked up spaces or line breaks on its way, such as one copied from a terminal where a long link wraps, is accepted instead of being called not an invitation.

## [0.1.0] - 2026-11-11

### Security

- Noodle Terminal no longer serves itself to web browsers. The terminal framework it is built with started a hidden companion page on a local port whenever it ran, and any program running as you could get the page's address and control Noodle Terminal through it; with `--web --bind` it listened on every network interface. Neither is built in any more, whatever the options or environment say.

### Added

- Noodle Terminal for Linux, on arm64 and x86_64: the same chats as on the Mac, from any terminal, over SSH too. Copying uses the terminal's own clipboard, links and files open with the system's default apps, and bots show their colours without the Mac's symbols.
- Download Noodle Terminal as a ZIP holding the signed and notarized `noodle` command, linked from the Noodle README.
- Noodle Terminal: chat with the bots and groups on your Noodle Hub from Terminal on your Mac. Join a Hub with an invitation, see your bots and groups with unread dots and pins, read and send messages, load earlier ones, and search bots, groups and messages.
- Bots and groups show their pictures, and pictures sent in a conversation show under their message. Terminals that can show images show them as they are; others show them in coloured blocks.
- Join several Hubs and switch between All and one Hub's bots and groups with Control-O. Hubs shows each one, pairs another device, manages users for admins, sets how groups notify you, and leaves a Hub.
- Control-K opens a command palette for the chosen bot, group or message: pin, archive, notifications, Kick, New Session, Organize, editing and deleting, tools, computers, browsers, sharing, sending a file, opening or saving a message's file, copying, reactions, and trying a message again.
- Make and edit bots and groups: name, description, backstory, harness, model, effort, colour and symbol.
- Messages show their markdown: headings and bold, italics, code, links, lists, quotes and code blocks. Click a link to open it in your browser, or open it from the command palette.
- Text fields keep a quiet grey border until you type in them, then a heavy one in the accent colour. The message field is a plain line under the messages, and typing in the list or the messages starts a message there.
- The list, the messages and the message field show which one has the keys, and Tab goes between them. Messages scroll with Page Up, Page Down, Home and End, and each conversation keeps its place. Clicking a Hub's name above a conversation lists the spaces to choose from.
- Messages show in bubbles, the bots' on the left and yours on the right in another colour, and the list reaches the bottom of the window.
