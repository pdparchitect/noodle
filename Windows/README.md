# Noodle for Windows

[![Windows (Alpha) arm64](https://img.shields.io/badge/Windows_%28Alpha%29-arm64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip) [![Windows (Alpha) x86_64](https://img.shields.io/badge/Windows_%28Alpha%29-x86__64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-x86_64.zip)

Noodle for Windows runs bots and groups on your PC using Claude Code and Codex.
Bots and groups on this PC and on joined Hubs share one sidebar.

It runs on Windows 10 and 11, on arm64 or x86_64.

## Install

1. Download the ZIP for your PC's processor:
   - [arm64](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip) for
     Windows on Arm, such as Snapdragon PCs and Windows running on an Apple silicon Mac.
   - [x86_64](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-x86_64.zip) for
     Intel and AMD PCs.

   Settings › System › About shows which one your PC is, under **System type**: "ARM-based processor" needs arm64.
   The x86_64 version also opens on Windows on Arm, but runs much slower there.
2. Unpack it where you keep your apps, for example in `%LOCALAPPDATA%\Programs`. Keep its files
   together.
3. Open `NoodleWindows.exe` in the `Noodle` folder. Noodle is not signed yet, so Windows SmartScreen asks
   first: choose **More info**, then **Run anyway**.

Noodle needs Microsoft's Windows App Runtime 1.8. If your PC doesn't have it, Noodle says so and
opens Microsoft's download for you. Install it and open `NoodleWindows.exe` again.

To remove Noodle, delete its app folder. The app keeps local bots and conversations in
`%LOCALAPPDATA%\Noodle\Workspace`.

## Get started

1. Install Claude Code, Codex or both with their own installers. Claude Code also needs
   [Git for Windows](https://git-scm.com/downloads/win).
2. Open Noodle. In **Settings › Harness**, choose **Sign In** beside your harness and follow the prompts.
   If a bot was already waiting for sign-in, choose **Retry Bots**.
3. Choose **New Bot**, pick its harness and describe its role. Use **New Group** to bring bots together.

Local bots run while the Noodle window is open. To connect to a remote Hub, choose
**Settings › Hub › Join Hub**, paste its invitation link and choose **Join**.
Use **Settings › Tools** to connect services. Open **More** beside Search to change the conversation
order or import and export bots and groups. Right-click a conversation for its actions.

To pair another device with this PC, open **Settings › Hub**, turn on **Let my devices reach this PC**
and choose **Add Device**. Hosting is off by default. Keep Noodle open and the PC awake while using it
from another device. Use **Remove** beside a device to revoke its access.

**Tasks** lists open and waiting work from this PC and joined Hubs. Select a task to reply or open
its conversation.

Press **Enter** to send, **Shift+Enter** for a new line or **Ctrl+Enter** to send immediately.
Type **@** and choose a bot with **Tab** or **Enter**. Under **Settings › Conversation**, you can
hide public descriptions in the @ menu, set how busy bots on this PC receive new messages and
choose when idle bots start fresh sessions. **Settings › General** shows groups with their own
notification preferences and lets you reset them to the default.

## What's different on Windows

- A bot works only in its own folder, but it can read anything your Windows account can. See
  [how the sandbox works](../docs/security.md).
- Calls, video and PDF previews, and computers and browsers for your bots are not on Windows yet.
- Noodle doesn't update itself yet: quit Noodle from its icon in the notification area, then download the new ZIP and
  replace the folder.
