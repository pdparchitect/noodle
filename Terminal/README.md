# Noodle Terminal

[![macOS 26 arm64](https://img.shields.io/badge/macOS_26-arm64-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-arm64.zip) [![Linux arm64](https://img.shields.io/badge/Linux-arm64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-linux-arm64.tar.gz) [![Linux x86_64](https://img.shields.io/badge/Linux-x86__64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-linux-x86_64.tar.gz) [![Windows (Alpha) arm64](https://img.shields.io/badge/Windows_%28Alpha%29-arm64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-windows-arm64.zip) [![Windows (Alpha) x86_64](https://img.shields.io/badge/Windows_%28Alpha%29-x86__64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-windows-x86_64.zip)

Noodle Terminal is Noodle, in a terminal. You chat with the bots and groups on your Noodle
Hub as you do in Noodle on a Mac or in Noodle Mobile, but in a terminal window instead of an
app window, on macOS, Linux and Windows. It works with Noodle Server just as it does with
Noodle Hub.

One conversation fills the window, newest message at the bottom, with the message field
under it. Everything else is a command: type `/` to see them.

## Installing

### On a Mac

Noodle Terminal needs macOS 26 on a Mac with Apple silicon.
The [Noodle Suite Installer](https://github.com/pdparchitect/noodle/releases/download/suite-latest/Noodle-Suite-Installer.pkg)
can install it for you: check Noodle Terminal in its list of apps, and the `noodle` command goes
in `/usr/local/bin`, which is already on your `PATH`. Or
[download Noodle-Terminal-arm64.zip](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-arm64.zip)
and open it to get the `noodle` command. Move it to a folder on your `PATH`, then run it:

```
mkdir -p ~/.local/bin
mv ~/Downloads/noodle ~/.local/bin/
noodle
```

If `~/.local/bin` isn't on your `PATH` yet, add `export PATH="$HOME/.local/bin:$PATH"`
to `~/.zshrc`. To update, download the ZIP again and replace the command.

### On Linux

Noodle Terminal runs on Linux on arm64 or x86_64, in any terminal, and over SSH too. Download it for
[arm64](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-linux-x86_64.tar.gz).
Install the `noodle` command and run it:

```
tar xzf Noodle-Terminal-linux-*.tar.gz
mkdir -p ~/.local/bin
mv noodle ~/.local/bin/
noodle
```

Copying puts text on the clipboard of the computer the terminal shows on, where the terminal allows it.

### On Windows

Noodle Terminal runs on Windows 10 and 11 on arm64 or x86_64, in Windows Terminal. Download it for
[arm64](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-windows-arm64.zip)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/terminal-latest/Noodle-Terminal-windows-x86_64.zip).
The ZIP holds a `Noodle Terminal` folder with `noodle.exe` and everything it needs, including Microsoft's
msquic and the Swift runtime, so nothing else needs installing; keep the folder's files together. In PowerShell:

```
Expand-Archive "$HOME\Downloads\Noodle-Terminal-windows-*.zip" "$env:LOCALAPPDATA\Programs"
& "$env:LOCALAPPDATA\Programs\Noodle Terminal\noodle.exe"
```

`noodle.exe` is not signed yet, so when you first start it from Explorer, Windows SmartScreen asks
first: choose **More info**, then **Run anyway**. Starting it from PowerShell, as above, does not ask.

To run it as `noodle`, add that folder to your `PATH` in **Settings → System → About → Advanced system
settings → Environment Variables**. To update, download the ZIP again and replace the folder.

Links and files open with the apps Windows chooses for them, and copying uses Windows Terminal's
clipboard.

### Building it

To build it from this repository instead, with Swift 6.4 (on a Mac, Xcode 27):

```
swift build -c release --package-path Terminal
Terminal/.build/release/noodle
```

## Joining your Hubs

The first time, Noodle Terminal asks for an invitation. On a device already paired with
your Hub, invite another device, then paste the invitation link or code into the message
field and press Return. To join another Hub, such as a friend's, type `/join` and the link.

The bots and groups of every Hub you join are together in All. `/space` shows one Hub's
instead, or All again, and Control-O goes to the next. `/hub` lists your Hubs and whether
they're connected; choose one to pair another device, manage its users if you're an admin,
choose how groups notify you, or leave it.

## Attach files

Drop one or more files into a message. You can also paste a list of file paths. Each file
appears in brackets with its name and size. If the paste includes other words, a missing
file or a folder, it stays as text.

To attach a screenshot, use `/paste`. You can also press Control-V, or Command-V on a Mac,
if your terminal passes the shortcut through. On Linux, this needs `wl-paste` or `xclip`.

Type a message before or after the files and press Return to send everything together.
Backspace immediately after an attachment removes it. Escape clears the draft.
If the conversation changes, the attachments are removed and your text stays in place.
You can send scripts as files. Noodle Terminal still won’t open a script you receive.

## Commands

Type `/` and the commands appear under the message field. Keep typing to narrow them, use
Up and Down to choose, Tab to complete, and Return to run. A name after the slash finds
bots and groups too: `/sc` and Return opens Scout. `/help` lists every command.

Conversations:

- `/switch` and a name goes to a bot or group; on its own, it lists them. `/bot` and
  `/group` list just those.
- `/search` and some words finds bots and groups by name and messages by what they say,
  including older ones. Choose a message to go to it.
- `/earlier` loads earlier messages.
- `/pin` and `/unpin` keep a bot or group at the top on all your devices; `/archive` takes
  it off the list, and `/archived` brings it back.
- `/notify` chooses how a group notifies you.

Messages: press Up with the message field empty to choose the newest message, and Up and
Down to choose another. These act on the chosen message, or the newest:

- `/copy` copies it, and `/react` adds or takes back a reaction.
- `/open` opens one of its links or files, and `/save` saves a file to Downloads.
- `/retry` sends a message that didn't go through again, and `/discard` deletes it.
- `/file` and a path sends a file. Use `/paste` to attach a picture from the clipboard.
- `/private` shares files and secrets with your own bot without putting them in the
  conversation, answers what the bot asks for, and removes what you shared.

Bots and groups:

- `/new bot` and `/new group` make one, asking one thing at a time in the message field.
  Return accepts each answer, and Escape stops.
- `/edit` changes the name and description, a bot's backstory and a group's bots;
  `/delete` deletes it, after asking.
- `/harness`, `/model`, `/effort`, `/colour` and `/symbol` change a bot's harness, model,
  effort, colour and symbol. `/member` chooses a group's bots.
- `/tool`, `/computer` and `/browser` choose what a bot can use, and `/share` who else
  can talk to it. In these lists, Space checks and unchecks, and Return saves.
- `/session` starts a bot on a fresh context, `/organize` asks it to tidy its workspace and
  memory, and `/kick` starts it again when it's stuck.
- `/activity` lists what one of your bots is doing on its Hub, newest first, as it happens.
  Return copies a line.

Hubs: `/join`, `/hub`, `/pair` to invite another of your devices, and `/user` to manage
the people on your Hub if you're its admin. `/quit` leaves Noodle Terminal.

To send a message that starts with a slash, type two.

## Approvals

When a bot needs your approval to use a tool, the call appears above the conversation,
even in another space. Noodle Terminal sends a desktop notification on Mac and Linux
and rings the terminal bell if it can’t send one.

Press Control-R while writing a message, or type `/approvals`. Use the arrow keys to
choose a call. Check the conversation, tool, decoded values and original input.
Invisible characters appear as codes such as `<U+202E>`. The bot’s reason appears
separately. Use Page Down to reach the end before approving. You can decline or
close the review at any time.

Press `a` to approve or `d` to decline, then `y` to confirm. Escape cancels the choice or
closes the review. Once you decide on any device, the call disappears.

## Keys

- Return sends what you typed. Control-J starts a new line.
- Escape closes a list, stops a form, leaves the chosen message or clears the draft.
- Page Up and Page Down scroll, and so does the mouse wheel; End goes back to the newest.
- Control-U clears what's before the cursor, and Control-W the word before it.
- Control-C clears the message field, or quits when it's empty.

The app uses the mouse wheel, so to select text with the mouse, hold Shift or Option while
you drag, whichever your terminal uses.

Messages show their formatting: bold, italics, code, lists and quotes, and links with where
they go. Files are listed under their message; open or save them with `/open` and `/save`.

## Using noodle from a script

Run noodle without arguments to pair and chat first. Scripts on this computer use the
same pairing and have your access to the Hub. Keep it private. Don’t copy it to a build
server or give it to another agent.

Start with these commands, replacing Studio and Team with your Hub and conversation.

    noodle hubs
    noodle --hub Studio bots ls
    noodle --hub Studio groups ls
    noodle --hub Studio status Team
    noodle --hub Studio messages Team --limit 20
    noodle --hub Studio approvals ls
    noodle --hub Studio watch Team --bot Blake --match finished

Use a name or an ID. With several Hubs, pass --hub. If names match more than once,
noodle lists the matching IDs. Reading leaves messages unread, even while the chat app
is open. To decide an approval, open Noodle interactively.

Messages come newest page first. Use --limit from 1 to 100 (default 50). For the previous
page pass its successor’s start as --before. For new messages pass the previous total
count as --after. Positions start at zero.

Watch starts with new messages and phase changes. Use --kind message or --kind phase,
--bot with a name or ID, --mention with a name or --match with text. Filters combine.
Mention and text filters show only messages. Watch prints one JSON object per line.
A ready event marks the start. After a gap event, watch reconnects, prints reconnected
and fetches missed messages where possible. Check status for phase changes during a gap.
An edited message can appear again with the same ID.

To send a message or kick a bot, use commands like these.

    noodle --hub Studio send Team "Ready for review"
    printf 'Here are the results' | noodle --hub Studio send Team - --attach report.txt
    noodle --hub Studio kick Blake

Put the message in one argument or pipe UTF-8 text. With no text or files, send reads
the pipe. Use - to read the pipe alongside files. Repeat --attach for several files.
With files alone, send leaves the pipe untouched.

Sending returns the message ID, conversation ID and attachment IDs in JSON. If the answer is lost, noodle gives you the message ID and stops.
Check messages for that ID before trying again. Kick returns the bot ID. If the Hub
asks for confirmation, use /kick in the chat app instead.

Commands other than watch print readable text in a terminal. Pipe the output or add --json for JSON.
Dates in JSON are milliseconds since 1970. Hidden characters appear as codes in text
and keep their original values when you read the JSON. Errors go to standard error.
Exit codes are 2 for a refusal, 3 for no match, 4 for no pairing, 5 for a connection
failure and 64 for invalid or ambiguous arguments.
