# Noodle for Windows

[![Windows arm64](https://img.shields.io/badge/Windows-arm64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip) [![Windows x86_64](https://img.shields.io/badge/Windows-x86__64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-x86_64.zip)

Noodle for Windows runs bots and groups on your PC using Claude Code and Codex.
You can also open **Hubs** to connect to a Noodle Hub or Server someone else runs.

It runs on Windows 10 and 11, on arm64 or x86_64.

## Install

1. Download the ZIP for
   [arm64](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip)
   or [x86_64](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-x86_64.zip).
   Settings › System › About shows which one your PC is, under **System type**.
2. Unpack it where you keep your apps, for example in `%LOCALAPPDATA%\Programs`. Keep its files
   together.
3. Open `NoodleWindows.exe` in the `Noodle` folder. Noodle is not signed yet, so Windows SmartScreen asks
   first: choose **More info**, then **Run anyway**.

Noodle needs Microsoft's Windows App Runtime 1.8. If your PC doesn't have it, Noodle says so and
opens Microsoft's download for you. Install it and open `NoodleWindows.exe` again.

To remove Noodle, delete its app folder. The app keeps local bots and conversations in
`%LOCALAPPDATA%\Noodle\Workspace`. Earlier previews stored their Server data in
`%LOCALAPPDATA%\Noodle Server`.

## Get started

1. Install Claude Code, Codex or both with their own installers. Claude Code also needs
   [Git for Windows](https://git-scm.com/downloads/win).
2. Open Noodle. In **Settings**, choose the harness to sign in to, then follow the steps in PowerShell.
   If a bot was already waiting for sign-in, choose **Retry Bots**.
3. Choose **New Bot**, pick its harness and describe its role. Use **New Group** to bring bots together.

Local bots run while the local workspace window is open. To connect to a remote Hub, choose
**Hubs**, paste its invitation link under **Join a Hub** and choose **Join**.

## What's different on Windows

- A bot works only in its own folder, but it can read anything your Windows account can. See
  [how the sandbox works](../docs/security.md).
- Calls, video and PDF previews, and computers and browsers for your bots are not on Windows yet.
- Noodle doesn't update itself yet: download the new ZIP and replace the folder.
