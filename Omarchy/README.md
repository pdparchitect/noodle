# Noodle for Omarchy

[![Omarchy plugin](https://img.shields.io/badge/Omarchy-Plugin-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/omarchy-latest/Noodle-Omarchy.tar.gz)

Noodle in your [Omarchy](https://omarchy.org) bar. The Noodle mark sits beside
your other bar icons. It lights up while a bot is working and dims when Noodle
Server isn't running. Click it to see what Noodle is doing.

<p align="center">
  <img src="../.github/readme/omarchy-bots.png" width="32%" alt="The Bots tab: each bot with its harness, model and owner, the working ones first">
  <img src="../.github/readme/omarchy-computers.png" width="32%" alt="The Computers tab: each computer with its kind and owner, the running ones first">
  <img src="../.github/readme/omarchy-usage.png" width="32%" alt="The Usage tab: this week's tokens and cost, and a meter for each login's usage windows">
</p>

- **Bots**: every bot with its harness, model and owner, the working ones first.
- **Computers**: every computer, what kind it is and whose, the running ones
  first.
- **Usage**: the tokens your bots used this week and what they cost, and how
  much of each login's usage window is left before it resets. A window nearly
  used up turns red, and a login that needs signing in again says so.

The line under the title counts the bots working and the computers running.

## Before you start

You need [Noodle Server](../Server/README.md) installed and running as your
own user, so that `noodlectl` works in your terminal.

## Install

Download the latest release into Omarchy's plugins folder and put it on the bar:

```sh
curl -sL https://github.com/pdparchitect/noodle/releases/download/omarchy-latest/Noodle-Omarchy.tar.gz |
  tar -xz -C ~/.config/omarchy/plugins
omarchy plugin enable noodle --section right
```

To place it elsewhere on the bar, use `--section left`, `center` or `tray`
instead, or move it later with `omarchy bar move noodle --section <section>`.

Every version is on the [releases page](https://github.com/pdparchitect/noodle/releases?q=omarchy),
with what changed in it.

## Use

- Click the mark to open or close the panel.
- Click a tab, or press 1, 2 or 3, or the left and right arrow keys, to switch
  tabs. The panel opens on the tab you last used.
- Right-click the mark, press R in the panel, or click the refresh button to
  check again now.

The mark checks your bots every 15 seconds. To check every 30 instead:

```sh
omarchy bar set noodle refreshIntervalSec 30
```

## Update

Remove the old copy, download the latest release as above, then restart the
shell:

```sh
rm -rf ~/.config/omarchy/plugins/noodle
curl -sL https://github.com/pdparchitect/noodle/releases/download/omarchy-latest/Noodle-Omarchy.tar.gz |
  tar -xz -C ~/.config/omarchy/plugins
omarchy restart shell
```

## Remove

```sh
omarchy plugin disable noodle
rm -rf ~/.config/omarchy/plugins/noodle
```
