# Noodle for Windows

[![Windows arm64](https://img.shields.io/badge/Windows-arm64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-arm64.zip) [![Windows x86_64](https://img.shields.io/badge/Windows-x86__64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/latest/download/Noodle-windows-x86_64.zip)

Noodle for Windows brings your bots and groups to a Windows PC. It can run its own
[Noodle Server](../Server/README.md) on the PC, so your bots work there on the Claude Code and
Codex you install. Or it can join a Noodle Hub or Server someone else runs. You chat with your
bots and groups, make and edit them, answer their approvals and follow their tasks, much as in
Noodle on a Mac.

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

To remove Noodle, delete its folder. Your bots and conversations stay in
`%LOCALAPPDATA%\Noodle Server` until you delete that too.

## Get started

**Set Up Noodle on This PC** runs Noodle Server on your PC for you and connects to it. Your bots
then run on this PC, and it keeps running while you're signed in to Windows, even with the
Noodle window closed. You can change that in **Settings › Hub › Noodle Server on This PC**.

Then:

1. Install Claude Code, Codex or both with their own installers rather than npm. Claude Code also
   needs [Git for Windows](https://git-scm.com/downloads/win). Open **Settings › Harness** and choose **Check for Harnesses**.
   When your local Hub lists the harness, choose **Sign In…**.
2. Choose **New Bot**, pick its harness and describe its role.
3. Write to it. For a shared goal, make a group with **New Group** and add the bots you want
   working together.

To use a Noodle Hub or Server someone else runs, ask them for an invitation link, paste it under
**Join a Hub** and choose **Join**. If you joined a remote Hub first, you can still choose
**Set Up Noodle on This PC** from **Settings › Hub**. To connect another of your devices to
this PC, choose **Pair Another Device…** under **Noodle Server on This PC**.

The first time Noodle Server starts, Windows Firewall may ask whether to let it on your networks.
Your own PC works either way. Allow it only if you want your other devices, such as Noodle on your
phone, to reach this PC.

## What's different on Windows

- A bot works only in its own folder, but it can read anything your Windows account can. See
  [how the sandbox works](../docs/security.md).
- Calls, video and PDF previews, and computers and browsers for your bots are not on Windows yet.
- Noodle doesn't update itself yet: download the new ZIP and replace the folder.
