# Noodle Computer changelog

## [Unreleased]

## [0.45.1] - 2027-01-01

### Changed

- Updated the live view code shared with the other apps. Computer controls are unchanged.

## [0.45.0] - 2027-01-01

### Added

- Paste text with ⌘V or Edit → Paste in Local Mac and Windows. Local Mac and Linux desktops also accept Paste in live views. Live views pick up Paste when the helper connects. Local Mac waits briefly for pointer movement to finish before pasting. Local Mac needs the updated desktop helper and Windows needs a guest agent that supports Paste.
- Paste text into the focused app on a Windows computer, including long messages and emoji.

## [0.44.0] - 2027-01-01

### Changed

- Updated the controller code shared with Play. Computer controls are unchanged.
- Bots can use terminals and transfer files while you watch a computer. They still cannot stop it until you close the view.

## [0.43.0] - 2026-12-31

### Added

- Run `noodle-computer --version` to see the app version, build date and commit.

## [0.42.3] - 2026-12-31

### Fixed

- Importing or exporting a single item now shows “1 item” in the transfer progress.
- File transfers and installer downloads keep item counts, sizes and speeds aligned as they change.
- Cancelling a file transfer on an updated Hub also stops the copy in Noodle Computer.

## [0.42.2] - 2026-12-31

### Added

- Right-click a computer’s icon while you edit it to copy it or save it as a PNG. In the icon window you can paste a picture there too.

## [0.42.1] - 2026-12-30

### Changed

- New Linux Container is now New Container.
- With Show in Dock off, Noodle Computer is now in the Dock while one of its windows is open, so it has its menu bar and is in the app switcher like any other app. It leaves the Dock when you close the last one.

### Fixed

- A computer Noodle Hub keeps for nobody any more, such as after its person was removed, stays out of your own in Noodle’s new Library.

## [0.42.0] - 2026-12-29

### Added

- Settings has a Companions tab for Noodle and Noodle Hub, where you can install or open them.

### Changed

- Search in Files is the system’s own search field. It stays open while it has text in it.

## [0.41.0] - 2026-12-29

### Removed

- The live picture of a bot’s terminal, for computers without a screen. Open a terminal on the computer instead.

### Fixed

- A Desktop kept for a Noodle Hub is offered with its screen while it is stopped or starting. Its panel was called Live, and it could be missing from the panel opened from your computers.

## [0.40.1] - 2026-12-28

### Changed

- Watching a computer live from another device is sharper. A Desktop is sent at its full size, and this Mac's own desktop as large as you show it, where text was always shrunk first. On a slow connection the picture goes back to the smaller size while it moves, and sharpens again once it stops.

## [0.40.0] - 2026-12-27

### Added

- Noodle Hub can browse the files of the computers it keeps for people, so their devices can list, change and move files in them, as Files does here, and open a person's own terminal in them.

### Fixed

- Right-clicking in this Mac's live view, when it is shared as a computer, right-clicks on the Mac.
- In a Windows computer's Files, deleting a folder that isn't empty is refused, as its question says. Before, the folder went with everything in it.

## [0.39.1] - 2026-12-26

### Fixed

- On the Mac, a Desktop or Shell computer that stops by itself, as when it runs out of memory, is shown as stopped and can be started again, where it stayed Running though nothing in it answered.
- On the Mac, watching a computer live ends as soon as the computer stops. A view left open could keep bots off the computer, and show its old screen after it was started again.

## [0.39.0] - 2026-12-18

### Changed

- A file `noodle-computer` downloads to this Mac, with `cp`, `download` or its agents' `download` tool, can be read only by you, as a private key needs to be.

### Fixed

- On the Mac, `noodle-computer cp` and bots take paths in the computer's home, such as `"Build box:.ssh/key.pem"` or `"Build box:~/key"`, as the help says, where they were refused with “Enter an absolute guest path.”
- `noodle-computer cp` and `ncomputer cp` wait for a computer that is already starting, and for a Windows computer they just started to be ready, instead of failing at once with “Computer did not start: Starting…” or “Windows is still starting.”
- A terminal shown live no longer shows some terminal codes as text, such as those Vim and Neovim send for keys, or colours written with colons.
- On the Mac, the bots a Windows computer is assigned to are told when it finishes installing on its first start, once it is ready to use, or when it could not, as on Linux.
- Windows computers now default to 1920 × 1080 on both Mac and Linux hosts with VirtIO graphics.

## [0.38.1] - 2026-12-16

### Changed

- A Local Mac's terminal welcome uses the same script as the Linux images, which shows a product's own artwork when it comes with one, as Pion's images do. Noodle Computer's welcome looks as before.

## [0.38.0] - 2026-12-10

### Added

- A Local Mac can sign into a standard account you already have: choose Existing Account and enter its name and password. Noodle Computer never changes that account, and removing the Local Mac leaves it and its files on your Mac.

### Fixed

- A Local Mac's desktop is sharp in a large or full-screen window. It is shown at up to the display's own resolution instead of a 1280-wide picture enlarged, and without black bars above and below.

## [0.37.2] - 2026-12-05

### Fixed

- On Linux hosts with less than 16 GiB of memory, Noodle Computer gives new Windows guests and their installer 4 GiB of RAM, matching the Mac default.
- Noodle Computer opens in each macOS account with Fast User Switching.

## [0.37.1] - 2026-12-03

### Fixed

- Starting a Local Mac no longer disconnects your VPN, Tailscale included, or switches Night Shift and True Tone off for several seconds. The network still pauses for about three seconds.

## [0.37.0] - 2026-12-01

### Changed

- `noodle-computer` and `ncomputer` answer people in readable text: computers and terminals as aligned rows, a terminal's output as itself. Add `--json` for the answer as one JSON document, as they printed before, now with `"version": 1`. `ncomputerctl` takes `--json` too. With it, a failure is `{"error", "code"}`, and every tool exits 64 when used wrongly and 69 when Noodle Computer is not running.
- `noodle-computer` and `ncomputer` name their commands in the singular: `terminal` lists your terminals and `template` the kinds of computer you can create. Bots call them by the same names.
- On Linux, `ncomputerd`, `ncomputerctl` and `ncomputer` no longer take `--socket` or `--data`: where ncomputerd keeps its computers and answers is said in `ncomputerd.yaml` alone, which they and Noodle Server all read, so none can be pointed somewhere the others do not look.

### Fixed

- On Linux, `ncomputerctl remove`, `set` and `update` find a computer by its ID or by its name however it is typed, typographic apostrophes and quotes included, as `ncomputer` does, and refuse a name two computers share instead of taking the first.

## [0.36.0] - 2026-11-30

### Changed

- When a registry refuses to download a container image, the message says registry sign-in is not supported yet, without naming the app.
- On Linux, a Desktop or Shell made from an image another computer already uses is ready in moments: computers share the image's unpacked system instead of each unpacking it again.
- On Linux, ncomputerd checks Linux computers' images for a newer version every 12 hours, and `ncomputerctl update` moves a computer to it, keeping people's files, as the Update button does on the Mac. `ncomputerctl list` shows which have one.
- On Linux, `ncomputerctl set` changes a stopped computer's processors, memory and network, and grows its disk, Windows' and a Linux computer's alike (a Linux computer's needs e2fsprogs on the machine), as Noodle Computer's window does on the Mac; `ncomputerctl list` shows what each runs with.
- On Linux, ncomputerd reads its settings from `ncomputerd.yaml` (`/etc/ncomputerd/` for the system service, `~/.config/ncomputerd/` for your own): where it keeps its computers, where clients connect and which accounts may. `ncomputerctl` reads the same file, so it finds ncomputerd wherever the file puts it; `--config` names another file.
- On Linux, `ncomputer` lets you and your agents use the computers: the same commands as the Mac's `noodle-computer` (terminals, files, making computers) and `ncomputer mcp` for agents such as Claude Code, plus `ncomputer cp` to copy a file to or from a computer as scp does, as `ncomputer cp key.pem "Build box:.ssh/key.pem"`, straight from your disk without passing through a conversation. A path without a leading slash, or starting with `~`, is in the computer's home. It never replaces a file on either side. The Mac's `noodle-computer` gains `cp` too.
- On Linux, bots are asked to stop a Windows computer left running unused when it came up by itself, once installed or after ncomputerd restarted, as they are for a computer they started.
- Noodle Computer's lines in the Mac's log, its Local Mac helpers' included, all come under `com.pdparchitect.noodle.computer`, in the categories `lifecycle`, `display` and `access`, until now `agents`. Error details, paths and command output show as `<private>`. Info lines, such as a Windows computer starting and stopping, are written only once the `NoodleLogDetail` default is on.

### Fixed

- On Linux, ncomputerd and `ncomputerctl` read `ncomputerd.yaml` only when nobody but ncomputerd's account and root can change it or a folder above it, so another account can't point it elsewhere or add itself to its clients.
- On Linux, making a Windows computer no longer fails with "A file with the same name already exists" when a downloaded disc it kept is a link to a file that has since gone; it downloads the disc again.
- While a Linux computer's image is unpacked, its progress says "Preparing the image…" rather than still "Checking and downloading the current image…".
- Copying a large file to or from a Shell or Desktop computer, in Files or by a bot, no longer fails after five minutes, or after ten for a bot: a larger file gets longer, enough for one of 8 GB.
- Upgrading a computer's image checks the new image without its network or desktop, so the check is quicker and a network problem no longer fails the upgrade.
- Upgrading a running computer whose image is already current leaves it running, instead of stopping it and starting it again.
- Bots can copy files to and from a Windows computer with paths written as Windows writes them, such as C:\Users\NAME\a.txt or C:/Users/NAME/a.txt, as well as /C/Users/NAME/a.txt.
- A request Noodle Computer does not handle, such as a change to a computer that leaves out what to change, is answered "Unsupported computer operation." instead of saying the computer is stopped or the terminal is gone.
- noodle-computer's help and MCP instructions describe each kind of computer, Windows and SSH included: Windows terminals are PowerShell, its file paths start with the drive letter, it needs macOS 27, it can only be lent and it needs a minute after starting.
- A Windows computer keeps its network address across restarts: every start gives its network card the hardware address it was made with instead of a new one.
- An agent's `noodle-computer mcp` connection keeps working after Noodle Computer updates: before its next call the tool restarts as the new version, on the same connection, instead of being refused as not the signed app it should be.

## [0.35.0] - 2026-11-27

### Added

- A stopped Windows computer's disk capacity can grow in Edit Computer; Windows uses the new space when it next starts.

### Fixed

- Windows computers created larger than 64 GB now use all of their disk: Windows extends C: into the rest when it starts.

### Changed

- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

## [0.34.1] - 2026-11-26

### Added

- License in the Help menu, between Help and the bug and feature links.

## [0.34.0] - 2026-11-25

### Changed

- Upgrading a computer’s image shows its progress in a window of its own, with Cancel Upgrade, then the result or why it failed, instead of inside Edit Computer.

### Fixed

- sudo in a Shell or Desktop computer no longer warns “unable to resolve host noodle-computer”: the computer now finds its own name.
- Upgrading to an image built on another system, such as another Linux release, no longer leaves a computer half one system and half the other, with programs missing their libraries. Home folders and /workspace come across; programs you installed need installing again.
- Shell and Desktop computers may manage their own network, so tools that need it, such as packet captures or a network tool installed with that permission, start instead of failing with “Operation not permitted”.

## [0.33.11] - 2026-11-19

### Changed

- The Cancel and Done buttons in the background and icon sheets take your accent colour instead of a fixed blue.

## [0.33.10] - 2026-11-15

### Added

- The Help menu has Report a Bug and Request a Feature, which open a new GitHub issue with Noodle Computer already chosen as the affected area.

## [0.33.9] - 2026-11-03

### Fixed

- Starting a Local Mac now really keeps you as the person at the screen. In 0.33.8 the switch back never happened, so AirPods, the camera and VPNs still followed the Local Mac account.

## [0.33.8] - 2026-11-03

### Changed

- Check for Updates now sits right under About in the app menu, with a separator before Settings.

### Fixed

- Starting a Local Mac no longer leaves macOS treating it as the person at the screen, which kept AirPods, the camera, VPNs and display settings tied to the Local Mac account. Networking pauses for a moment while the Mac switches back.

## [0.33.7] - 2026-11-02

### Fixed

- Starting a Local Mac no longer takes over the Mac's hardware settings. macOS treated the Local Mac's account as the person at the screen, so AirPods disconnected, custom modifier keys stopped working, and Night Shift and True Tone followed that account until you logged out. Starting the updated app also corrects a Mac left in this state.

## [0.33.6] - 2026-11-01

### Added

- Watch and use a Local Mac live from Noodle on iPhone and iPad, or from another Mac, through Noodle Hub, as other computers already could: its desktop, with taps, clicks, scrolling and typing. A stopped Local Mac starts when someone opens it.

### Fixed

- A Local Mac no longer asks to be enabled again while its helper is already running. macOS can lose track of the registered helper, and Enable Local Mac then failed with "Operation not permitted".

## [0.33.5] - 2026-10-28

### Changed

- The Edit Computer toolbar button uses a plain pencil icon.

## [0.33.4] - 2026-10-26

### Fixed

- A Local Mac desktop no longer keeps every frame it has shown in memory. Left open for a day, it could take tens of gigabytes and slow the whole Mac down.
- A Local Mac whose account can also see another account's display shows its own desktop instead of refusing with "more than one display of its own". The main desktop is still never captured. ([#190](https://github.com/pdparchitect/noodle/issues/190))
- A Local Mac started alongside several others no longer stops on "The user declined TCCs" although Screen Recording is allowed. macOS briefly refuses the permission check while accounts log in, so the desktop now tries again for a few seconds.
- When a Local Mac desktop cannot be shown, Try Again starts it again without stopping the computer.

## [0.33.3] - 2026-10-25

### Changed

- When a Local Mac cannot show its desktop because its account has no display of its own, or more than one, the message lists the displays the account sees: each one's number and size, whether it is built in and whether it belongs to the main desktop. The same list goes to the log, so a report can say what macOS gave the account. Which display may be shown is unchanged, and the main desktop is still never captured.

## [0.33.2] - 2026-10-24

### Fixed

- Clicking back into a window no longer leaves it ignoring every click until you move it. When macOS didn't bring the app forward on the first click, the next click now goes through.
- A computer that failed to start can be deleted. It stayed in Needs attention with Delete dimmed, although nothing of it was running. A computer that failed to stop and may still be running still has to be stopped first.
- A computer that cannot start because this Mac is out of disk space says so, and points to Settings → Storage to free some.

## [0.33.1] - 2026-10-22

### Fixed

- Noodle Computer no longer grows in memory after Settings was opened once: the closed Settings window kept updating out of sight for as long as the app ran.

## [0.33.0] - 2026-10-20

### Added

- Bots can list their own terminals on a computer with `terminals`: when each was opened and last used, whether a command is running in it and whether it has exited, so they can find and close terminals they lost track of. Apps outside Noodle get the same command in noodle-computer.

### Changed

- A Local Mac's desktop and windows update up to 60 times a second instead of 12, and mouse and keyboard input reaches them without waiting on each earlier event. They arrive through memory Noodle Computer shares with the Local Mac, not as compressed images, so the picture is exact, with no compression blur.

### Fixed

- Copy in the Edit menu and ⌘C copy the text selected in a computer's terminal. Copy used to stay dimmed and nothing reached the clipboard. With nothing selected ⌘C does nothing, and ⌃C still interrupts the running command.
- Terminals that bots lost track of, for example after a restart, no longer fill a computer until no bot can open one, which failed with "Too many terminal sessions". A bot's terminal sitting idle at its prompt that nothing has read or written for 30 minutes is closed; one running a command, such as a long build, is kept however long it takes. SSH and Windows computers cannot tell whether a command is running, so there an unused terminal is kept for six hours, as on a Local Mac until it is restarted after this update. Your own terminals are never closed.
- Control-C interrupts the command running in a Local Mac terminal. Its shell had no controlling terminal, so Control-C did not reach the command.

## [0.32.2] - 2026-10-18

### Fixed

- Your own terminal on a Local Mac always opens, however many shells bots and other apps have left open, instead of failing with "Close an unused terminal before opening another". Shells that have ended no longer count towards their limit.
- A computer made by the Hub or another app no longer switches the sidebar to it, or to the Hub space; what you are looking at stays selected.
- A computer that stops responding, for example after running out of memory, no longer locks Noodle, the Hub and bots out of every computer until Noodle Computer is restarted, which failed with "Computer connection write failed" or "Computer disconnected or timed out".

## [0.32.1] - 2026-10-17

### Fixed

- Closed sheets and Settings windows are freed, so the app no longer slows down the longer it runs.
- Local Mac computers keep running while your Mac is locked, and can be started then, instead of stopping with "Needs attention". Their terminals and files keep working; the desktop preview pauses until you unlock the Mac.

## [0.32.0] - 2026-10-17

### Changed

- Settings › Storage shows how much space can be freed and a single **Free Up Space** button. It removes unused downloads and the copy of each computer's disk kept from before its last image upgrade, and returns space computers no longer use inside their disks, which previously only grew. If computers are running, you choose between stopping them to free everything or freeing space from stopped computers only, and a progress bar shows each step.

## [0.31.1] - 2026-10-16

### Changed

- Upgrade appears in Edit Computer and the computer's menu only when a newer image is available.

## [0.31.0] - 2026-10-16

### Added

- SSH computers: **New SSH Computer** adds a server or other machine you reach over SSH, including through Tailscale SSH, with a terminal and files like other computers. It signs in with no key or password, a new or existing key, or a password, kept in your Keychain and changeable later in Edit Computer. Bots can use it as they use other computers.

## [0.30.0] - 2026-10-15

### Changed

- The background picker offers 40 gradients in place of four, from pastels to neutrals, as a grid of round swatches. Gradients are no longer dimmed, so they show their true colours.
- The shaded band at the top of the window is gone.
- Icon editors show a Picture or Symbol switch, with only that choice's options beneath it, in place of Use Symbol Instead. Switching to Symbol and back keeps the picture until you press Done, and Create Image… reads Edit Image… when there is a picture to start from.

### Fixed

- Computer icons made from your own or generated pictures look smooth at small sizes instead of pixelated.

## [0.29.0] - 2026-10-14

### Added

- Bots and apps outside Noodle can stop a computer, as they could already start one. A computer you are watching live is left running.
- A bot or app outside Noodle that starts a computer and then leaves it unused is reminded to stop it, after the computer has run for 30 minutes with nothing using it for 15. Computers you start yourself are left alone.

### Fixed

- An app outside Noodle that is turned away is told why, instead of sometimes getting "The connection closed."

## [0.28.0] - 2026-10-12

### Added

- You can drop a picture from Finder or a browser onto a computer's icon editor to use it as its icon, as you already could for backgrounds.

### Fixed

- Clicking into a window from another app with the trackpad no longer leaves the window ignoring clicks for a while. The sidebar, buttons and everything else could stop responding until macOS gave up waiting for the first click to finish.

## [0.27.1] - 2026-10-12

### Fixed

- A sheet can no longer get stuck on screen after the window it belonged to has gone. Its buttons did nothing and only quitting removed it; such a sheet now closes on its own.

## [0.27.0] - 2026-10-12

### Removed

- Backgrounds stored inside a computer by versions before 0.3.0 are no longer shown; choose the background again in Appearance.

### Fixed

- Settings and sheets no longer bounce when you scroll them while everything already fits; only content taller than the window scrolls.

## [0.26.0] - 2026-10-10

### Changed

- Sheets that change size hide their content while they resize, animate to the new size and fade the content back in, as Settings does, and never grow taller than the screen; taller content scrolls, with the scrollbar clear of the rounded corners.
- Settings never grows taller than the screen; a tall tab scrolls.

### Fixed

- Stopping the Local Mac signs its account out in the Mac's login records too, so `who` and `last` no longer show it as still logged in.

## [0.25.0] - 2026-10-10

### Changed

- Switching tabs in Settings hides the old tab while the window resizes, then fades in the new one once the window has its size, as in Safari.

## [0.24.0] - 2026-10-09

### Added

- Windows computers use the Mac's graphics processor with the original signed Windows driver. Multiple Windows computers can run at the same time.
- On macOS 27 or later, Desktop computers draw with this Mac's graphics processor. The desktop and apps that use OpenGL run faster and leave the Mac's processor freer; the browser still draws without it.

### Changed

- Desktop computers follow their window's size unless Resize desktop with window is turned off. Windows computers keep a fixed 1920 × 1080 display.
- Settings > Agents shows its setup commands only while Allow agents is on, each behind an Instructions button.

### Fixed

- Windows screens show one pointer, restoring the Mac pointer over the window controls and margins.
- Windows computers reconnect after restarting, including when 3D graphics is active.
- Windows computers scroll in the same direction as the Mac when natural scrolling is on, instead of the opposite one.
- Windows computers show their desktop at 1920 × 1080 instead of 1024 × 768.

## [0.23.0] - 2026-10-08

### Changed

- Noodle Hub's computers are in their own space instead of under Hub in the sidebar. Switch with the Spaces menu: Personal (⌘1) for your own, Hub (⌘2) for the Hub's, with a section for each person they are kept for. The menu shows once the Hub keeps computers on this Mac.
- Settings > External Tools is now Settings > Agents, and the sidebar section for what agents create is called Agents.
- Settings > Agents shows each setup command in full in a box with a copy button, as Noodle's Settings shows installation commands.
- The New Computer, New Windows and Local Mac windows now change size at once as their contents change, instead of animating.
- Settings > Agents lists each allowed app as one row with the number of computers it may use; click it for its switches, or remove it from its `…` menu or the sheet.

### Fixed

- Settings > Storage no longer counts space twice when computers are copies of each other or of the Windows installation. Each row shows only the space its files hold alone, and space the copies share is listed once, as Shared between copies.

## [0.22.0] - 2026-10-08

### Added

- Windows computers, on macOS 27 or later. New Windows downloads Windows 11 for Arm from Microsoft, installs it while showing its progress, and keeps the installation, so later Windows computers are ready after a few minutes of setup. The desktop takes the Mac's keyboard and mouse, and Terminal (PowerShell) and Files work as on the other computers. Windows stays unactivated until you enter your own product key.
- Agents outside Noodle, such as Claude Code and Codex, can use Noodle Computer through the `noodle-computer` command or as an MCP server. It is off until you turn on Settings > External Tools. You are asked before each app is first allowed in, before it creates a computer and before it borrows one of yours. Each app sees only the computers it created or you lent it, and you can change that in Settings. Computers these apps create are listed under External Tools in the sidebar. You are warned when an app is not from an identified developer, or when it runs whatever it is given, such as Terminal. Switching a computer off for an app closes its terminals there. Bots in Noodle cannot use it.
- Files can select several items at once, as in Finder: Shift-click or Command-click, Select All, or drag across icons. Delete, Duplicate, Export, and dragging work on the whole selection. Right-clicking an item outside the selection acts on that item, and deleting several items removes nothing if one of the folders is not empty.

## [0.21.2] - 2026-10-03

### Changed

- The toolbar's Edit Computer button shows a More icon (…) instead of a settings-like sliders icon.

## [0.21.1] - 2026-10-01

### Fixed

- The computer library opens on a Mac account with a long user name, instead of showing "Computer connection path is too long." Update Noodle as well.

## [0.21.0] - 2026-09-30

### Changed

- Let a live viewer that fell behind pick up again from a small picture built on what it has shown, instead of a full new picture about 40 times larger. Update Noodle, Noodle for iPhone and Noodle Hub as well.

## [0.20.0] - 2026-09-29

### Changed

- Send sharper live video when a desktop or terminal cannot be captured at full speed, using the whole rate the viewer's connection takes. It used to go at about a third of it.
- Stop live video from stuttering every two seconds on a slow connection: a key frame goes only to a viewer that needs one. Update Noodle and Noodle for iPhone as well, so their live views ask for one when they cannot go on.

## [0.19.0] - 2026-09-29

### Added

- Linux containers show **Upgrade available** in the list when their image has a newer version.

### Changed

- Getting a computer's latest image is now called **Upgrade** instead of **Update**, so it is not confused with saving settings.
- Edit Computer matches New Computer: grouped cards, switches for Networking and desktop resizing, and the same hints.

### Fixed

- The App Settings button stays at the right end of the toolbar when the file browser is open.

## [0.18.0] - 2026-09-29

### Changed

- The file browser says when a folder is empty, holds only hidden files or has nothing matching the search, instead of showing a blank area.
- Desktop computers are shown natively instead of through a web page: sharper, with the keyboard and pointer going straight to the computer. A desktop keeps its own resolution unless **Resize desktop with window** is on in its editor. Agents and people watching from Noodle Hub see and use the desktop even when its window is closed. **⌘C** and **⌘V** copy and paste between the Mac and the desktop; the desktop sees your Mac clipboard only when you paste.
- Desktop computers need the latest Desktop image. Choose **Update** to start one made earlier; its files are kept.
- Computer no longer asks for Local Network access.
- Desktop computers can be made with networking off.
- **New Container** is now **New Linux Container**, beside **New Local Mac**.
- A Local Mac’s desktop blurs while you resize its window and sharpens once you let go, like a Linux desktop does.
- **Resize desktop with window** can be turned on when creating a Desktop computer.
- A stopped Linux computer’s CPUs, memory and networking can be changed in its editor.

### Removed

- **New from Container Image**, and computers made from other container images or showing a web page. Such a computer no longer starts; move it to the Trash.

### Fixed

- Stop now stops a Linux computer whose system ignores the request to shut down, such as an installer, by forcing it to stop after 30 seconds.
- Computer no longer shows its window when Noodle starts it in the background; it opens in the Dock only.

## [0.17.0] - 2026-09-28

### Changed

- Under Hub in the sidebar, computers Noodle Hub keeps are grouped under the people they are for. Needs the latest Noodle Hub.
- The app icon uses Apple's system blue, the same flat blue as the other Noodle apps.

## [0.16.0] - 2026-09-28

### Changed

- Watching the computer live from Noodle Hub runs at up to 60 frames a second instead of 30, costs this Mac less for each frame and, while the picture stays still, sends nothing and checks it only a few times a second, so the picture keeps up better.
- Computers Noodle Hub keeps for its bots are listed under Hub in the sidebar, apart from your own.
- Computer follows the system's light or dark appearance instead of always being dark.
- Delete, Delete Computer, Clean Caches and Restart, Enable Account Helper and the New Container, New from Container Image and New Local Mac commands no longer end in an ellipsis.
- Check for Updates, in the app menu and Settings > Update, no longer ends in an ellipsis.
- Buttons that only open System Settings or a web page no longer end in “…”; “…” is kept for commands that ask for something before they act.

## [0.15.1] - 2026-09-27

### Fixed

- Lighten live video when Noodle Hub says the viewer's connection is slow, so the view keeps up instead of stuttering.
- Live video keeps a steady frame rate, and the app stays responsive while someone watches. Encoding each frame no longer holds up the app.

## [0.15.0] - 2026-09-26

### Added

- Let Noodle Hub show a computer live to the person who owns it, its desktop or the terminal a bot shared, and take their clicks, typing and scrolling. A stopped computer starts when someone opens it, and if the bot's terminal closed meanwhile, the view opens a new one for it.
- Let Noodle and Noodle Hub make new computers from your templates, change a computer's name, description and icon, and move a computer to the Trash, so you can set up a bot's computer without switching apps.

### Changed

- A request from a newer Noodle or Noodle Hub that this version cannot read says to update Noodle Computer, instead of that the data could not be read.
- Stream live views to Noodle Hub as video, pushing each picture as soon as it is ready, at the size of the viewer's window, and skipping old pictures for a viewer that falls behind. While someone watches a computer, bots cannot use it until they close the view.

### Removed

- Remove .noodlecomputer files and their Quick Look previews. Noodle shares computers as links now, which select and start the computer.

### Fixed

- Opening the app again brings the copy already running to the front instead of starting a second one on the same data, however it is started.

## [0.14.0] - 2026-09-25

### Removed

- Remove the experimental Omarchy preset. Existing Omarchy computers keep working and now show as Linux.

## [0.13.2] - 2026-09-24

### Changed

- Build and sign Computer with Xcode, like the other Noodle apps. Nothing you use changes.

## [0.13.1] - 2026-09-22

### Fixed

- Sign out a Local Mac's background account when nothing has been connected to it for five minutes, for example after Computer crashed, was force quit or took too long to quit. These sessions used to keep running with a full desktop until the Mac restarted. Opening Computer lets the helper do this cleanup, and Start still reconnects within those five minutes.

## [0.13.0] - 2026-09-21

### Added

- Check for updates when Noodle's Settings > Companions asks: its Update action opens Computer and starts the check. Computer now owns the `noodlecomputer` URL scheme for this.
- Add an optional description of up to 500 characters to each computer in its editor. Assigned bots see it alongside the name when choosing a computer, and preview cards leave it out.

## [0.12.0] - 2026-09-21

### Changed

- Rename the Settings > Update button to Install Update… once a newer version is found. The app menu keeps Check for Updates….
- Show the full name, Noodle Computer, in the menu bar, like the other Noodle apps.
- Release builds no longer include the launch checks that only development builds use, making the app smaller.

## [0.11.0] - 2026-09-20

### Changed

- Accept connections from Noodle's bundled Computer tool extension as well as from Noodle itself. Both are checked by code signature and build channel and count as the same owner of a bot's terminals, so Noodle can still close them when access ends. Noodle still decides which computers a bot may use.

## [0.10.0] - 2026-09-19

### Fixed

- Stay out of the Dock and app switcher when Show in Dock is off; opening a window or a request from Noodle no longer brings the Dock icon back.
- Read a chosen icon image in the background, so a large file no longer freezes the icon editor.
- Say that an unreadable icon image could not be used, instead of asking for one smaller than 50 MB.

### Added

- Show when a newer version is available in Settings > Update, and badge the Update tab on macOS 26 and later. The app asks its updater when Settings opens, without offering the update; versions you chose to skip are not announced.
- Choose a macOS system wallpaper as the background. Choose Background opens a System Wallpapers dialog showing thumbnails of the wallpapers already on this Mac, including dynamic ones, macOS's bundled video wallpapers and downloaded aerials, which play as animated backgrounds; clicking one chooses it. Wallpapers that System Settings has not downloaded are left out, and a Wallpaper Settings link opens System Settings to download more; the dialog refreshes on return. Reading downloaded wallpapers adds read-only sandbox exceptions for macOS's downloaded-wallpaper and aerials folders.

### Changed

- Tighten the content panel's corner radius so the screen's corners sit evenly inside the window's.
- Move the Create button into the sidebar's toolbar, after the sidebar toggle; it returns to the window toolbar while the sidebar is hidden.
- Move the App Settings button, shown when both Show in Dock and Show in Menu Bar are off, to the end of the toolbar instead of beside the sidebar.
- Start Create Image from the still image being previewed, however it was chosen, instead of only from Photos and generated images.
- Explain that an iCloud photo may need downloading when Photos cannot provide the chosen background.

## [0.9.0] - 2026-09-18

### Fixed

- Focus inactive windows on the first content click before allowing controls or computer input to respond, using the suite's shared behavior.

### Added

- Ship a signed, notarized DMG alongside the ZIP, with large app and Applications icons and a drag-to-install layout.
- Add independent Show in Dock and Show in Menu Bar settings, with a menu for opening the library and saved computers using the app’s symbol. Dock visibility defaults to on and menu bar visibility to off.
- Add a standalone symbol SVG and automatically compose the full icon SVG, PNG sizes and packaged macOS icon on every build.

### Changed

- Share the existing transparent wallpaper window host with Noodle Browser to keep native sidebar compositing consistent.
- Share the existing content clipping and panel insets with Noodle Browser.

## [0.8.1] - 2026-09-17

### Added

- Open multiple Local Mac windows individually or use Open All Windows to pop out visible root windows with their sheets and dialogs. New windows tile automatically on each monitor; Open All Windows also restores and re-tiles existing previews. Opened windows remain available across Computer views, and input activates the selected guest window.

### Fixed

- Preserve individual pop-out sizes when opening all Local Mac windows; arrange them without enlarging them to fill the screen, shrinking only when needed to fit.
- Recover Focus Window and its input after a Local Mac restart when macOS omits the frontmost app, using verified accessibility focus within the assigned account.
- Use the same compact toolbar shadow as Noodle and Applet, keeping desktop and terminal content clear.
- Focus the existing library window when opening computer attachments, selecting their computer without presenting the window again.
- Include the desktop helper's Apple Events entitlement and usage description so Local Mac commands can request approval to automate apps.
- Close Focus Window automatically when its source popup or window closes, and ignore late replies from the ended preview.
- Keep Local Mac Setup out of the Dock and app switcher, including during background registration checks.
- Recover idle Local Mac helpers after signed app replacement without depending on an authenticated request reaching the old executable.
- Add Repair Local Mac in Setup to reload a stuck registered helper, wait for macOS registration to settle, and retain accounts and files.
- Quit Computer Dev before installing a replacement so the running app cannot keep serving requests from a removed executable.

## [0.8.0] - 2026-09-17

### Changed

- Place the optional Focus Window action after the Desktop, Terminal and Files controls.
- Rename the development app and setup helper to Dev, preserve existing accounts and registered helper paths, and separate development and test document types from production.

### Added

- Pop the focused Local Mac window into an interactive, resizable preview from the toolbar, with a sharper capture that includes child windows while retaining the normal desktop view.

### Fixed

- Keep Focus Window available when optional accessibility ancestry is unavailable or its root cannot be matched to a captured window.
- Disable Focus Window during shutdown and reject queued preview requests once stopping begins.
- Focus the owning root window when a sheet or popup is selected, include its dialogs, and keep the preview anchored to the document as dialogs open and close.
- Initialize new Dev accounts with a shell banner hook pointing to their own Dev desktop helper instead of the production filename.
- Avoid a dangling background-color pointer when starting Focus Window capture, which could crash the desktop helper.
- Allow Local Mac deletion after a failed start or while waiting for desktop permissions; stop the owned background session before removing its account.
- Reveal a verified standalone desktop helper for macOS permission approval, label it correctly in Finder, and keep missing permissions from starting a capture request that can time out.
- Stop recreating retired Local app aliases during subsequent Dev installations.
- Recover the Local Mac helper after an app update even when macOS rejects the old executable's reply, and offer operation-specific recovery when deletion cannot reach the helper.
- Check Local Mac home access before deleting files, explain macOS privacy denials with an action to open Full Disk Access, and retain the account when cleanup cannot finish.
- Install development builds in /Applications so separate Local Mac accounts can launch their helper, and report inaccessible app locations before account login.
- Distinguish Noodle Computer Setup and Noodle Computer Dev Setup in macOS background items and approval messages.
- Detect Local Mac registration and approval before startup, show first-time setup as an expected state, and refresh it after returning from System Settings instead of reporting a broken computer.
- Remove the empty library's container-only creation button; use the toolbar's plus menu for all computer types.
- Isolate Noodle Computer Dev's library, connection group, Local Mac services and account credentials from the installed release, and pair it only with Noodle Dev.
- Remove SwiftPM's generated package-framework search path from packaged apps.

## [0.7.2] - 2026-09-16

### Fixed

- Reconnect the terminal and file browser when restarting a failed Local Mac connection, and prevent an unfinished terminal startup from restoring the old connection.
- Remove development-only Metal toolchain framework search paths from packaged apps.
- Suppress settings scrollbar flashes during tab changes and dynamic window resizing on macOS 27, restoring indicators after the layout settles.

### Added

- Show the images' Noodle Computer welcome banner in Local Mac interactive terminals, including Terminal.app inside the managed desktop, while preserving existing shell settings.
- Drop images, videos, and direct web media links onto the background preview using the same importer and drop target as Noodle and Applet.

## [0.7.1] - 2026-09-15

### Changed

- Use a plus icon for the toolbar's Create menu.

### Fixed

- Keep other Local Mac folders readable while one folder waits for macOS consent, and prevent repeated folder reads from filling the file-operation queue.
- Detect an unlaunchable Local Mac account helper promptly and offer registration repair after app signing changes, preserving accounts and files.
- Explain how to restore the existing Local Mac credential's Keychain access when a signing change prevents background login.
- Keep Local Mac permission recovery in computer settings, show only the current desktop issue, and clear stale input errors when control is restored.

## [0.7.0] - 2026-09-14

### Changed

- Keep container and Local Mac creation separate; name the standard image flow “New Container” and expose Local Mac in both creation menus.
- Use the shared name, icon, background and automatic-start conventions for Local Mac creation; show account resources in its settings without container or display-resolution assumptions.
- Start repository-owned desktop images through their authenticated startup contract and honor image appearance/session defaults, while retaining startup support for existing saved images.

### Fixed

- Repair damaged Local Mac desktop helpers, publish updates atomically with rollback, and reconnect to updated lifecycle services without resetting their approval or retained accounts.
- Report Local Mac folder permission denials accurately, include account folder access descriptions, and keep desktop capture and input responsive while file operations wait for macOS consent.
- Clear Local Mac capture coordinates when recording fails so input cannot use a stopped display.
- Handle Control-C explicitly in the focused terminal and add an Interrupt Command context-menu action.
- Treat an intentional Local Mac stop as normal shutdown, ignore stale connection callbacks, and preserve connection state when a status refresh fails.
- Verify Local Mac helper protocol compatibility before capture and keep display separation checks active during status updates and frame delivery.
- Start Local Mac capture independently of resolution changes; remove unused display/window-targeting experiments, the obsolete Finder command and service re-registration maintenance path.
- Capture the verified Local Mac display as a whole so sharing controls no longer cover each window’s traffic-light buttons.
- Resolve the file browser's Home shortcut through the running system and account, including non-root Linux image users, instead of assuming `/root`.
- Use the normal stopped-computer screen and toolbar Start for Local Mac; show the enable action only when startup finds the account service unavailable.
- Remove the Open Finder recovery button and its banner from the Local Mac desktop.
- Deliver Local Mac pointer and keyboard sequences through the verified background session, preserve drag releases under input load, and capture app shortcuts while the native desktop has focus.
- Keep trailing decimal zeroes and use equal-width digits in image download progress so changing byte counts and speeds stay visually steady.
- Local Mac desktop capture now checks the desktop helper's own permissions when launched by the account service.
- Map Local Mac pointer coordinates correctly through the preview’s aspect-fit padding.
- Stop reading scroll-wheel properties from ordinary mouse events, which caused AppKit to discard clicks and movement before they reached the Local Mac account.
- Remove persistent display-resolution diagnostic banners from the Local Mac viewer; keep those details in logs.
- Disable the managed account's idle screen saver at startup so unattended Local Mac desktops do not automatically lock after inactivity.
- Use a short current-folder prompt in Local Mac shells, without the generated account or host name; preserve existing shell customizations.
- Use the shared native file browser for Local Mac, including navigation, icon/list views, Quick Look, folder transfers, drag-and-drop, renaming and duplication. File operations remain confined to the managed account's home, with atomic uploads and cancellation cleanup.

### Added

- Experimental Local Mac computers backed by retained standard accounts, with a 1280 × 800 native viewer, account terminals and file transfers, and saved `.noodlecomputer` previews. Account setup uses an explicitly enabled lifecycle helper; stopping retains the account and its permissions.
- Prepare a per-account setup-skip marker and onboarding history before background login so Local Mac opens its desktop without clicking through Setup Assistant.

### Known limitations

- Local Mac remains experimental and depends on private macOS APIs investigated on macOS 26.6.2. Live validation of the final signed app's permissions, agent access, update/reconnect, sleep/wake, and reboot behavior remains outstanding; see [Local Mac validation](https://github.com/pdparchitect/noodle/blob/computer-v0.7.0/Computer/LocalMac/README.md#validation).

## [0.6.0] - 2026-09-14

### Fixed

- Repair terminal prompt release checks after moving shell configuration, covering both root and non-root prompts.
- Explain blocked Local Network access with Open Settings and Try Again actions, include a reason in macOS's permission prompt, and return the actual startup failure to the CLI. Failed computers can be started again after recovery.
- Preserve the Quick Look extension's root view while loading saved computer previews and redraw after native resizing, keeping its view connection and displayed content intact.

### Changed

- Remove unused command and preview-cache helpers, and exercise normal cache expiration in the file-browser regression fixture.
- Own `.noodlecomputer` reference files and sandboxed Quick Look previews and thumbnails. Opening a file selects and starts its computer in the main window, without an extra preview window or agent assignment checks. Saved previews work offline and show only their desktop or terminal content, without extra titles or footers.
- Honor the image's configured user and environment in native terminals, agent terminals, commands, and file transfers, allowing the Shell and Desktop images to use a non-root account with sudo.
- Support Command-K to clear terminal output while preserving current input, and start the guest’s configured interactive shell so history and line editing work on images that provide Bash or Zsh.
- Explain invalid container image names with copyable corrections before downloading, and give recovery steps for missing images, denied access, download limits, and registry failures.
- Publish `Noodle-Computer-arm64.zip` and its checksum under stable filenames so download links follow the current release.

## [0.5.0] - 2026-09-13

### Changed

- Simplify the stopped-computer message in Noodle's live display, removing the CLI command and computer ID.

### Added

- Import folders from Finder or the file picker, preserving nested and empty folders, with byte/item progress and cancellation. Completed items are kept when cancelled; existing items are never overwritten.
- Export folders to Finder or a chosen location with progress and cancellation, discarding incomplete exports. Drop imports directly onto subfolders, highlight folder targets, and use native copy/move cursor feedback consistently in icon and list views.

## [0.4.0] - 2026-09-12

### Added

- Support native file upload/download requests from Noodle agents using the existing guest file helper, with bounded streaming, private staging, and capability discovery.

### Changed

- Simplify the Computer setup, file, integration, and release guides; separate build instructions from the README.

## [0.3.0] - 2026-09-11

- Install the Go compiler in release preparation so the guest file helper is included in published builds.
- Add a screenshot gallery to the Computer README.
- Use consistent native toolbar styling and sizing for file navigation, the view selector, actions and search, keep the collapsed search button round, and vertically center the search text and caret.
- Show file navigation, layout, actions and search in the main window toolbar only while Files is selected, with Back/Forward on the left, the remaining file controls on the right, and no folder-name label.
- Remove the transient folder-loading spinner so the Files toolbar stays still when navigating or refreshing.
- Place Start/Stop before one segmented toolbar control for Desktop, Terminal or Files, showing only available views and keeping the desktop connection and shell session alive. Use standard spacing between Edit and Start/Stop.
- Align file sizes with their rows and keep filenames on one line with ellipsis truncation.
- Keep Files uncluttered with a single compact navigation bar, an animated expanding search field, and file actions in menus. Match the terminal's background colour and opacity, add a gallery layout, and support Finder-style arrow keys, type-to-select, Command-Up/Down, history and rename shortcuts.
- Match Noodle's full background support through a shared importer and renderer: still images, multi-frame HEIC/HEIF, and muted looping MP4/M4V/MOV video, with the same limits, Photos and Image Playground choices, hidden-window pausing, and Reduce Motion behavior. Keep media in each computer's private library and preserve existing image backgrounds.
- Add a Finder-style Files view for running containers, with native folder/file icons, icon and list layouts, folder navigation, file imports/exports and Finder drag-and-drop, rename, duplicate, move, and empty-folder/file deletion. Preview supported images, PDFs and text with Quick Look, capped at 20 MB per file and a 100 MB expiring private cache.
- Crossfade window backgrounds when switching computers or applying a background, matching Noodle's timing and respecting Reduce Motion. Prepare images before fading and keep the empty library's default background opaque.

## [0.2.1] - 2026-09-11

- Run Computer, Noodle integration and shared-protocol release tests concurrently; image preparation starts without waiting for app compilation.
- Recover publication from already verified release artifacts when a workflow stops after tagging.

## [0.2.0] - 2026-09-10

- Publish Computer automatically from its VERSION file after all selected release checks and packaging succeed, with derived tags and verified images published first.
- Keep the networking requirement beside its toggle so switching computer types does not resize Advanced Options.
- Smoothly animate the create-computer dialog's size, Advanced Options expansion and collapse, and disclosure chevron, respecting Reduce Motion.
- Add Settings → Storage with Studio’s usage summary, cache preview, refresh and confirmed cleanup/restart flow. Remove unused image and installer caches while preserving computer disks, writable layers, recovery copies and startup files.
- Choose what to create with selectable computer cards showing each option's icon, name and description, replacing the Template dropdown.
- Simplify template and networking descriptions, remove redundant settings help, and load template names, types, images and resource settings from an extensible container registry instead of fixed presets.
- Explain image registry failures with the requested image and HTTP status, including missing image tags, instead of an opaque “RegistryClient error 0”.
- Store container images as read-only bases with persistent writable overlays. Update from the computer context menu or Edit Computer pulls the current image, preserves local changes, verifies startup and switches disks atomically. The new layout does not migrate older flat disks.
- Place Update above Start/Stop with a separator in the computer context menu, place Update beside Stop at the bottom of Edit Computer, and remove the ellipsis from Stop.
- Start newly created computers automatically, with an enabled-by-default toggle in Settings → General.
- Align the visible bottom edge of the WebKit and terminal panels with the sidebar by correcting the extra one-point bottom inset.
- Include the current application ZIP and checksum in the `computer-latest` release Assets, alongside the update feed, so manual downloads are easy to find.
- New Desktop and Shell computers fetch the current `:latest` image from GHCR, including refreshed network setup files, so image fixes no longer require an app release. Image selection is refreshed for each new computer.

## [0.1.2] - 2026-09-10

- Restore the missing Check for Updates menu command and add Settings → Update using Noodle's layout, with the installed version, automatic checks and opt-in automatic download/install. Automatic installation remains off by default.

## [0.1.1] - 2026-09-10

- New computers use the digest-pinned 0.1.2 images, with the Noodle terminal welcome, black desktop terminal and window borders, and rounded desktop panel. Existing computer disks and customisations are not replaced.
- Preserve Desktop and Shell recognition for computers created with previously released images when the default image digests advance; existing disks remain unchanged.
- Native and agent terminal sessions use the image's interactive shell startup hook, so new images can show the Noodle welcome without changing non-interactive command output.
- Remove automatic centering of the embedded desktop canvas to prevent a dark top strip at odd viewport sizes. Custom web applications are unaffected.
- Inset terminal and desktop clipping by one point to match the native sidebar's inner glass edge, keeping their shared layout bounds unchanged.
- An empty library or cleared computer selection now has an opaque default background instead of showing other windows through the content area.

## [0.1.0] - 2026-09-10

- New Shell and Desktop computers use the public, digest-pinned `noodle-computer-shell-image` and `noodle-computer-desktop-image` packages. Desktop includes a lighter wallpaper and terminal palette. No compatibility aliases for pre-release image names are retained.
- Real-desktop snapshot verification requires an actual rendered preview and exercises forced browser letterboxing and stretching against the captured native pixels, including light wallpapers; an icon fallback no longer counts as success in this integration test.
- Desktop snapshots capture the native remote framebuffer rather than the browser viewport, removing baked-in grey letterboxing and avoiding browser-scale distortion.
- Desktop thumbnails fill a consistent card area, anchored at the top-left and cropping overflow instead of fitting the entire desktop. Full live previews are unchanged.
- Sharper display attachment previews preserve up to 1440 pixels with lossless PNG when possible, use larger proportionate cards, and explain when a snapshot is unavailable. Detailed images remain within the existing attachment size limit.
- The personal terminal uses a portable working-directory prompt instead of displaying a literal `\w` in desktop images.
- Terminal and display previews offer Get Noodle Computer when the app is missing, using the same download flow as setup.
- Display cards wait briefly for a rendered page and use the computer-icon fallback instead of saving blank or loading previews.
- Runtime compatibility checks identify which app needs updating before using unsupported Computer capabilities.
- Noodle-inspired Computer icon with the shared cobalt and cream palette.
- Simplified presentation commands infer the computer from a terminal ID, and web previews no longer require a terminal. Ambiguous shell sessions require an explicit choice.
- Computer previews remember their last window size and position and stay within connected screens.
- Quick Look-style frosted preview frames with compact headers and rounded live terminal/web content.
- Standalone computers with Desktop, Shell and custom container images.
- Shared agent assignments, quiet discovery and interactive computer previews in Noodle.
- Independent signed releases and a download entry point from Noodle.
- Signed automatic update checks, with user-controlled installation.
