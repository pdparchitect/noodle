# Noodle Server

[![macOS 26 arm64](https://img.shields.io/badge/macOS_26-arm64-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-macos-arm64.zip) [![Linux arm64](https://img.shields.io/badge/Linux-arm64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-arm64.tar.gz) [![Linux x86_64](https://img.shields.io/badge/Linux-x86__64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-x86_64.tar.gz) [![Computer for Linux arm64](https://img.shields.io/badge/Computer_for_Linux-arm64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Computer-linux-arm64.tar.gz) [![Computer for Linux x86_64](https://img.shields.io/badge/Computer_for_Linux-x86__64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Computer-linux-x86_64.tar.gz) [![Applet for Linux arm64](https://img.shields.io/badge/Applet_for_Linux-arm64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Applet-linux-arm64.tar.gz) [![Applet for Linux x86_64](https://img.shields.io/badge/Applet_for_Linux-x86__64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Applet-linux-x86_64.tar.gz) [![Browser for Linux arm64](https://img.shields.io/badge/Browser_for_Linux-arm64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Browser-linux-arm64.tar.gz) [![Browser for Linux x86_64](https://img.shields.io/badge/Browser_for_Linux-x86__64-E95420?logo=linux&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Browser-linux-x86_64.tar.gz) [![Windows (Alpha) arm64](https://img.shields.io/badge/Windows_%28Alpha%29-arm64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-windows-arm64.zip) [![Windows (Alpha) x86_64](https://img.shields.io/badge/Windows_%28Alpha%29-x86__64-0078D4?logo=windows&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-windows-x86_64.zip)

Noodle Server is [Noodle Hub](../Hub/README.md) without its window, for Linux, the Mac and
Windows. It is the same Hub that runs in a Mac's menu bar, but you set it up in one file and run it
with commands: on Linux as a service that starts with the machine, on a Mac or Windows in a
Terminal or PowerShell window. It runs bots for the people you add, on the Claude Code
and Codex you install, with your sign-ins kept on the server. Each bot works in a sandbox of its
own, and sees nothing of the server, of you or of anyone else's bots.

The people you invite chat with their bots from Noodle on a Mac, Noodle Mobile and Noodle
Terminal, the same way as with Noodle Hub in the menu bar. They can connect tools for their
bots; on Linux, [Noodle Server Computer](#computers) adds computers for them and their bots, and
[Noodle Server Applet](#noodlets) runs the noodlets their bots make. Linux also supports
[Codex bot calls](#bot-calls). Call alerts and new reply notifications are separate.
Server does not yet send background notifications for new replies.

A large Linux machine can host [several independent Hubs](#multiple-hubs-on-one-linux-machine)
under separate accounts, giving different teams or households their own Hub on the same hardware.

## Quick setup

Noodle Server needs a Linux machine or virtual machine with systemd, on arm64 or x86_64. It
cannot run its bots inside an ordinary container. To run it on a Mac instead, see
[On a Mac](#on-a-mac).

Download Noodle Server for
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-x86_64.tar.gz),
then let it set itself up:

```
tar xzf Noodle-Server-linux-*.tar.gz
sudo noodled/noodled setup
```

On Ubuntu 24.04, setup checks the installed daemon as its service account and loads
its AppArmor profile if needed. If it reports an existing profile or a load error,
see [AppArmor on Ubuntu 24.04](#apparmor-on-ubuntu-2404).

Setup checks the machine and offers to install what is missing: bubblewrap and Claude
Code or Codex. It asks what to call the server, which interface or IP accepts devices, how devices away from home reach it, and your
name; writes the configuration; installs the service; signs the server in to each harness; starts
it; and prints a link and QR code that pair your first device. It asks before every change. Run
it again on a server already set up and it keeps your configuration, or moves it aside with the
date in its name if you choose to start over.

The rest of this page is what setup does, for doing it by hand, and how to run the server after.

## AppArmor on Ubuntu 24.04

Server uses Bubblewrap to keep each bot in its own workspace. Applet and Browser use it
to sandbox web pages. [Ubuntu 24.04 restricts user namespaces](https://documentation.ubuntu.com/release-notes/24.04/#unprivileged-user-namespace-restrictions)
by default. When AppArmor blocks Bubblewrap, Server can stop at startup with
`bwrap: setting up uid map: Permission denied`.

These steps are for manual installation. If setup found a different profile, have your
administrator review it before making any changes. Keep any local permissions you need.

Skip this step if AppArmor is off, if `sysctl -n kernel.apparmor_restrict_unprivileged_userns`
doesn't print `1`, or if the service already has a working profile. Keep the system-wide
restriction on. Each package includes a profile for just its service at its standard,
root-owned path. It does not cover a copy run from the download folder.

From the directory **containing** the unpacked folder, run this once for each service
you install, before starting it. Use `noodled` for Server, `nappletd` for Applet or
`nbrowserd` for Browser. Ubuntu loads the profile again at boot.

```
service=noodled
sudo install -m 644 "$service/$service.apparmor" "/etc/apparmor.d/$service"
sudo apparmor_parser -r "/etc/apparmor.d/$service"
```

For Server, install the executable at `/usr/local/bin/noodled` as shown in the setup
or manual instructions. Only the daemon has the profile. `noodlectl check` can check
your configuration but may say it cannot verify the daemon's sandbox. After starting
Server, look for `sandbox bubblewrap available` in `journalctl -u noodled`.

If you already installed an older download without a profile, unpack the latest one
for that service and install its profile as above. Restart the installed service with
`sudo systemctl restart "$service"` when nobody is using it. For Applet or Browser,
open a noodlet or browser page to verify the sandbox.

## Tab completion

In Bash, Zsh or Fish, type `noodlectl tool ` and press Tab to see the commands. Try
`noodlectl tool list --person ` for people or `ncomputerctl set ` for computers.
Commands and options work offline. For names, use a shell running as the service account
with the service running. Put `--config` and the path to your configuration before the
command to choose a server. For example, type `noodlectl bot edit --person Ada `
and press Tab for Ada's bots.

Linux setup installs the completions. Open a new shell. Bash needs `bash-completion`
for automatic loading, and Zsh needs `compinit`. For a manual installation or on a Mac,
put the command on your PATH and run the line for your shell from the download folder.
Use `ncomputerctl` in place of `noodlectl` for Server Computer on Linux.

```
# Bash
source share/bash-completion/completions/noodlectl

# Zsh
autoload -Uz compinit && compinit
source share/zsh/site-functions/_noodlectl

# Fish
source share/fish/vendor_completions.d/noodlectl.fish
```

To keep this across sessions, add the line for your shell to its startup file using the
full path to the script. You can also print a fresh script with `noodlectl completion bash`,
`noodlectl completion zsh` or `noodlectl completion fish`.

## Installing by hand

These steps are for Ubuntu 24.04; elsewhere, install the same packages.

Install the packages it needs:

```
sudo apt install bubblewrap curl libcurl4t64 libxml2 libsqlite3-0 libopus0
```

Download Noodle Server for
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-linux-x86_64.tar.gz),
then give it an account of its own and put it in place:

```
tar xzf Noodle-Server-linux-*.tar.gz
```

On Ubuntu 24.04, follow [AppArmor on Ubuntu 24.04](#apparmor-on-ubuntu-2404) for `noodled`.

```
cd noodled
sudo useradd --system --no-create-home --shell /usr/sbin/nologin noodled
sudo install -d -m 700 -o noodled -g noodled /var/lib/noodled
sudo install -m 644 -o root -g root webrtc-helper.NOTICE /usr/local/bin/
sudo install -m 755 -o root -g root webrtc-helper /usr/local/bin/
sudo install -m 755 noodled /usr/local/bin/
sudo install -m 755 noodlectl /usr/local/bin/
sudo cp -R share/. /usr/local/share/
sudo install -D -m 644 noodled.yaml /etc/noodled/noodled.yaml
sudo install -m 644 noodled.service /etc/systemd/system/
```

To update, unpack the new download in a fresh directory and open its `noodled` folder.
Install `libopus0` for calls if it is missing. Replace the call helper and the commands
from the same download, then restart the service:

```
sudo install -m 644 -o root -g root webrtc-helper.NOTICE /usr/local/bin/
sudo install -m 755 -o root -g root webrtc-helper /usr/local/bin/
sudo install -m 755 noodled /usr/local/bin/
sudo install -m 755 noodlectl /usr/local/bin/
sudo cp -R share/. /usr/local/share/
sudo install -m 644 noodled.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl restart noodled
```

Running `sudo noodled/noodled setup` from the new download does the same and keeps your configuration.
It asks before it restarts the server, as that interrupts bots that are working. If you updated with setup before, up to
0.30.0, restart the server once: the old version went on running.

## Other Linux distributions

Noodle Server runs on any Linux with systemd. It needs the same things as on Ubuntu, under much the
same names:

- **bubblewrap**, 0.8 or later, from your distribution's packages.
- **curl, libxml2 and SQLite**, which most distributions have already.

Setup installs bubblewrap, and Node.js for the harnesses it installs, with apt, dnf, zypper or pacman.

Noodle Server finds each harness where your distribution's packages or `npm install -g` put it, such
as `/usr/bin` or `/usr/local/bin`, each time it starts, so one installed again in another of those places
is found there. A harness installed under your home folder, as mise, nvm or a harness's own installer puts
it, is out of the `noodled` account's reach: install it for the whole system. To use one somewhere else,
give its full path in the configuration.

## Harnesses

Install Claude Code, Codex or both where the `noodled` account can run them, for example:

```
sudo npm install -g @anthropic-ai/claude-code @openai/codex
```

Noodle Server never installs or updates them; you do, as you would on your own machine.

## Setting it up

Everything is in `/etc/noodled/noodled.yaml`, which explains each setting:

- the harnesses, by where their program is, each with any profiles: logins of their own, such
  as for another account;
- plans, saying which harnesses and profiles their people may use, which models, and how many
  tokens, and where a bot continues when its own login runs out of usage;
- how often a bot with nothing to do checks on its work: every 30 minutes unless you say otherwise,
  or never;
- on Linux, how much memory and how many processes all bots together may use, and each person on a
  plan with all their bots; none unless you say.

A plan can also lend no harness. Write that as an empty list:

```yaml
plans:
  Guests:
    harnesses: []
```

People on it talk with bots others share with them, take part in groups, and bring bots from their own Mac, which run
there. They keep computers, browsers and noodlets as their plan allows. They just can't have bots that run on your
server. If someone moves to such a plan, their bots finish what they're doing and then wait. Chats stay, and the bots
start again by themselves once the plan has their harness. `noodlectl user plan` names these bots and asks first.

Check it after every change:

```
noodlectl check
```

It lists every mistake with where it is in the file, and the logins nobody has signed in to yet. While
the server runs, it also names the bots that would stop with the changed file.

## Network access

Without a `network` section, only programs on the server itself can connect, through
`127.0.0.1` and `::1` on UDP port 38415. Invitations contain only loopback addresses, and
the server does not ask the router to forward a port. `noodlectl` still works through
its local socket, and bots can still use external services.

To accept other devices, specify every binding explicitly:

```yaml
network:
  bindings:
    - interface: enp3s0
      port: 38415
      open-router-port: false
    - interface: tailscale0
      port: 39000
      open-router-port: false
  addresses:
    - host: noodle.example.com
      port: 38415
```

Each `interface` accepts an interface name, an assigned IPv4 or IPv6 address, or `all`.
An interface name selects its eligible IPv4 and IPv6 addresses; an IP selects only that
address. Quote IPv6 addresses, such as `interface: "fd00::20"`, and names containing
spaces, such as `interface: "Ethernet 2"` on Windows. Link-local addresses are omitted.
To accept connections on every interface, use one binding with `interface: all`.
Do not combine overlapping bindings on the same port.

The server advertises the selected addresses and ports to clients. `addresses` adds
hostnames or IPs, each with its own port; it does not make the server listen there.
Choose a reachable address when devices connect from outside your network.

`open-router-port` defaults to `false`. Set it to `true` on the binding whose UDP port
the router should forward. It needs an IPv4 route through that interface. With `all`,
it uses the default router. The server keeps the forwarding renewed and asks the router
to remove it when it stops. A refusal is logged and retried while local connections
remain available. Firewall rules on the machine remain under your control.

On Linux and Windows, address selection restricts which addresses accept Hub connections.
Network utilities can still show wildcard UDP sockets. Use the machine's firewall to
block packets on other interfaces before they reach the process.

An unavailable interface, an unassigned IP or overlapping bindings prevents the server
from listening; it never falls back to `all`. Restart after changing bindings or the
addresses assigned to a selected interface. Use `noodlectl check` before restarting.

The former top-level `port` and `address` settings are no longer accepted. Move them into
`network.bindings` and `network.addresses` before upgrading. Setup asks which interface
to use, defaults to localhost, and writes an explicit binding with router forwarding off.

## Bot calls

On Linux, a Codex bot can ring its owner's connected devices over their paired connection.
Calls require a working sandbox, the packaged `webrtc-helper` beside `noodled`, and
`libopus0`. If one is missing, `noodlectl check` and the server's log say which and what to do.
Voice starts when the owner answers. Server and the voice provider process
the audio. The provider receives the call reason and conversation context.

To wake a sleeping iPhone, opt in when setting up Server or add this to `noodled.yaml`:

```yaml
calls:
  push: true
```

Run `noodlectl check` and restart Server. The phone needs to be paired and reachable
over the Hub connection to answer. Noodle Push can see the server address, Hub and
device identifiers, the Apple routing token, call ID and timing. Caller details are
encrypted. Push receives no audio, messages, call reason or transcript. Enabling
call alerts does not publish Hub addresses or turn on widget updates through Push.

With `push: false` or no setting, connected devices can still ring. If Push is unavailable,
a sleeping phone may miss a call. Reconnecting during the 45-second ring period gives
only the remaining time. Server does not send a late alert.

## Alerts for sleeping phones

An iPhone that is asleep can hear of a new reply, an approval, a question or a bot that needs you to sign in, through
Noodle Push. This is off until you
turn it on:

```
sudo -u noodled noodlectl alerts on
```

It takes effect at once, and no bot is stopped. This is tested on Linux only. Each iPhone joins when Noodle next connects on it, with a version that
supports this. `noodlectl alerts` says whether it's on, and `noodlectl alerts off` turns it off and forgets what the
phones allowed.

The alert itself says only "Something new from your bots". The phone then asks your server for the message and shows
it. If it can't reach the server, those words stay. Muted groups and Mentions Only count here too.

Noodle Push can see the server address, Hub and device identifiers, the Apple routing token and the time. It can also
tell that two alerts are about the same chat, but not which one. It can't see who wrote or what.

## Signing in

Sign the server in to each harness, and to each profile, as the `noodled` account:

```
sudo -u noodled noodlectl harness login claude-code
sudo -u noodled noodlectl harness login codex/Work
```

Each runs the harness's own sign-in. Bots use the login from their next start.

To see every login, whether it is signed in, which plans lend it and how much of each usage window it
has used while the server runs:

```
sudo -u noodled noodlectl harness
```

## Starting

```
sudo systemctl enable --now noodled
journalctl -u noodled -f
```

After changing the file, run `noodlectl check`, then `sudo systemctl restart noodled`.

## Multiple Hubs on one Linux machine

Run each Hub under its own Linux account, with its own configuration, data folder, control
socket and service. Give each a different UDP port, even when the accounts differ. People,
bots, plans, invitations and sign-ins belong to their own Hub; give each Hub a distinct name
so people can tell them apart in Noodle.

This is a useful way to divide a powerful server between several teams. Memory, processors
and disk space are shared by all the Hubs, so set each Hub's memory and process limits with
enough capacity left for the others and the operating system. A memory percentage is a share
of the whole machine: setting every Hub to 75% can overcommit it.

`noodled setup` manages the single default service. For additional Hubs, follow
[Installing by hand](#installing-by-hand), using a separate account and paths for each.
For example, use `noodled-work` and `noodled-home` accounts, with copies of the supplied service
named `noodled-work.service` and `noodled-home.service`. In the Work service, change these settings:

```ini
[Service]
User=noodled-work
Group=noodled-work
ExecStart=/usr/local/bin/noodled run --config /etc/noodled-work/noodled.yaml
StateDirectory=noodled-work
RuntimeDirectory=noodled-work
```

Keep the other settings from the supplied service, including `Delegate=memory pids` for bot
limits. In Work's configuration, set these alongside its harnesses and plans:

```yaml
name: Work Hub
data: /var/lib/noodled-work
socket: /run/noodled-work/noodled.sock
network:
  bindings:
    - interface: all
      port: 38416
```

For Home, use `noodled-home` in the account, service and paths, another name, and port `38417`.
Keep each data folder readable only by its own account, as in the installation steps. Allow
each Hub's UDP port through the firewall and configure its own reachable addresses and router
forwarding when needed, as described under [Network access](#network-access).

Reload the services and start both:

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now noodled-work noodled-home
```

Run administration and harness sign-in commands as the intended account, always naming its
configuration. For example:

```sh
sudo -u noodled-work noodlectl check --config /etc/noodled-work/noodled.yaml
sudo -u noodled-work noodlectl user --config /etc/noodled-work/noodled.yaml
```

For [tool sign-in](#signing-in-to-tools-on-linux), give each Hub its own encryption key. In its
service, use `LoadCredential=noodle-tool-key:/etc/credstore/noodled-work-tool-key` for Work,
and the corresponding Home path, keeping each key for future restarts and backups.

## Signing in to tools on Linux

People add tool connections and assign them to their bots from Noodle, as with the Mac Hub.
To enable tool sign-in, give the server a key once:

```sh
sudo install -d -m 700 /etc/credstore
sudo sh -c 'umask 077; test -e /etc/credstore/noodle-tool-key || openssl rand -out /etc/credstore/noodle-tool-key 32'
sudo systemctl restart noodled
```

The supplied service already requests this key. For an older service, run
`sudo systemctl edit noodled` and add:

```ini
[Service]
LoadCredential=noodle-tool-key
```

Then restart the service. For a user service, keep the key in
`~/.config/credstore/noodle-tool-key` and use `systemctl --user` instead.

The server keeps tool sign-ins encrypted in its data folder.
Keep the same key: replacing it makes existing saved sign-ins unreadable. Without a key,
the server logs why tool sign-in is unavailable and refuses sign-in; tools needing none
still work.

## Managing tool connections

Use `noodlectl tool` to list connections, or add `--person Ada` to see only Ada's.
Run these commands as the server's account, as with the commands for people and bots.
Each connection belongs to one person and starts with no bots assigned.

To add an MCP service with an API key or token:

```sh
sudo -u noodled noodlectl tool create Work --person Ada --url https://tools.example.com/mcp --auth token --header Authorization --scheme Bearer
sudo -u noodled noodlectl tool credentials Work --person Ada
sudo -u noodled noodlectl tool check Work --person Ada
sudo -u noodled noodlectl tool assign Work --person Ada --bot Alfred
```

The credentials command asks for the token with typing hidden. Use the header and scheme
your provider specifies; for a query parameter instead, use `--parameter api_key` in place
of `--header`. For a service needing no sign-in, create it with `--auth none` and skip
the credentials command. `check` contacts the service and lists the tools it offers.

For a client ID and secret:

```sh
sudo -u noodled noodlectl tool create Work --person Ada --url https://tools.example.com/mcp --auth client --token-url https://tools.example.com/token --scope read
sudo -u noodled noodlectl tool credentials Work --person Ada --client-id my-client
```

It asks for the secret with typing hidden. On Linux, storing either kind of credential
requires the server key described above. Saved credentials stay encrypted on the server;
listing and inspecting a connection never reveals them.

`noodlectl tool catalog` lists the shipped presets, including those requiring browser
sign-in, with their type, sign-in requirement, runtime availability and setup fields.
Choose one by name or ID with `--preset` instead of `--url`, filling its fields with
repeated `--field key=value` options.

```sh
sudo -u noodled noodlectl tool create "Ada's notes" --person Ada --preset Notion
```

This creates Ada's own connection; it does not sign her in or give any bot access.
The administrator supplies any required setup fields, such as a domain, tenant or
client ID. Ada then opens the connection in her connected Noodle app and completes
browser sign-in. Assigning the connection to a bot can happen before sign-in, but the
bot still needs the connection authenticated before it can use it.

Custom connections created with `--url` default to browser authentication (`--auth oauth`)
and await the owner's sign-in. Choose `--auth none` explicitly for a service needing no sign-in.
For a preset taking two credential values, use
`tool credentials <tool> --person Ada --pair`.

API connections need a server build that includes their adapter. **Adapter not loaded**
describes the server's runtime, independently of the owner's sign-in; the connection's
settings can still be prepared. The stock Server ships the standard MCP presets.

```sh
sudo -u noodled noodlectl tool inspect Work --person Ada
sudo -u noodled noodlectl tool edit Work --person Ada --name Accounts
sudo -u noodled noodlectl tool unassign Accounts --person Ada --bot Alfred
sudo -u noodled noodlectl tool logout Accounts --person Ada
sudo -u noodled noodlectl tool delete Accounts --person Ada
```

Names or connection IDs work in these commands. Edits keep settings you do not specify;
changing the service address or authentication details clears its saved credentials.
`logout` forgets credentials on the server. Deleting asks first and removes the connection,
its credentials and its bot assignments; `--yes` skips the question for scripts.

For scripts, `credentials --token-stdin` reads a token from standard input, or
`--client-id <id> --secret-stdin` reads a client secret. `--input <file>` or `--input -`
accepts credentials together; `noodlectl help` shows the accepted fields. Keep secrets out
of command arguments. These commands also take `--json`; in that mode supply credential
input explicitly, and use `--yes` when deleting.

Browser OAuth, device-code and AWS sign-in are not offered through `noodlectl` yet.
Use a connected Noodle app for browser sign-in. These commands manage web MCP services;
they do not add tools that run as a local program.

## Adding and inviting people

People aren't in the file: you add them to the running server, and setup adds you as its admin.
`noodlectl` is the server's tool for you, its admin; it asks the running server, as its own
account.

```
sudo -u noodled noodlectl user add Ada --plan Family
sudo -u noodled noodlectl user invite Ada --qr
```

`noodlectl user` on its own lists everyone. `noodlectl user` can also rename someone, keeping their
devices and bots, suspend and resume them, move them to another plan, make them an admin, and
remove them with everything they keep; `noodlectl help` shows how. Adding someone already there
with the same settings changes nothing, so a script can run it every time, and `--id` gives
someone the same ID wherever you set them up.

`noodlectl user invite` prints a link that pairs one device for Ada and works for 15 minutes. With `--qr` it also
draws the link's QR code, which Noodle on a phone can scan; `--png ada.png` saves it as a picture
to send. On a Mac, Ada chooses **Join** under Noodle Hubs in **Settings → Hub** and pastes the link.

Devices use the addresses in their invitation. To accept them from another machine,
configure [network access](#network-access). For devices away from home, enable router
forwarding or forward the UDP port yourself, and add the hostname and port they can reach.

## Managing people's bots

```
sudo -u noodled noodlectl bot
sudo -u noodled noodlectl bot create Alfred --person Ada --harness codex/Work --model gpt-5-codex
sudo -u noodled noodlectl bot edit Alfred --person Ada --harness claude-code --effort high
sudo -u noodled noodlectl bot transfer Alfred Bea --person Ada
sudo -u noodled noodlectl bot log Alfred --person Ada --follow
sudo -u noodled noodlectl bot heartbeat Alfred off --person Ada
sudo -u noodled noodlectl bot archive Alfred --person Ada
```

`noodlectl bot` lists every bot people keep on the server, with whose it is, how it runs and
what it's doing. You can turn a bot's heartbeat off or on, run it in its sandbox or with extended
access where the server allows it, archive it and bring it back, or delete it, as its owner can
in Noodle.

`noodlectl bot create` makes a bot for someone, which is theirs as if they had made it in Noodle.
`noodlectl bot edit` changes a bot's name, harness, model, effort or description, keeping what you
don't give, and the bot starts again with the change. Give the harness as the file names a login,
such as `codex` or `codex/Work`: it must be one the person's plan lends, and so must the model.
Without `--model`, the bot runs on the harness's default model, or the first model the plan allows.

`noodlectl bot transfer` gives a bot to someone else, with its workspace and its owner's
conversations with it, after asking you. It becomes theirs as if they had made it, and its old
owner no longer has it: it leaves their groups, stops being shared with the people they shared it
with, and loses the connections and computers they let it use. If the new owner's plan doesn't
lend the harness or model it runs on, give one it does with `--harness`, `--model` and `--effort`.

`noodlectl bot log` shows what a bot has been doing since the server started, as **Show Activity**
does in Noodle on a Mac: what it ran and when, with any output under it. With `--follow` it keeps
showing what the bot does as it happens, until you press Control-C. The server keeps only a bot's
latest activity, and none from before it started.

Name a bot by its name, adding `--person` when several people's bots share it, or by
its ID. Its owner's devices see the change, and the server's activity log says who made it.

## Moving bots and groups

Bots can move from Noodle on a Mac to the server with their memory, files and their chats with you,
and groups with their messages. In Noodle, choose **File → Export…** and select the groups and bots
to move. Selecting a group includes every bot in it. You can search without losing your selections.
Click **Export…**, choose a folder, then click **Export**. Noodle saves them together in one
`.noodleexport` folder and archives them on the Mac, so they stop working there. Copy the folder to the
server, somewhere the server's account can read, and import it for its person:

```
scp -r ~/Desktop/"CBK Dev.noodleexport" server:/tmp/
sudo -u noodled noodlectl import "/tmp/CBK Dev.noodleexport" --person Ada
```

Each bot keeps its name, model and effort. If the person's plan doesn't lend the harness or model
one ran on, give one it does with `--harness`, `--model` and `--effort`. Each starts fresh with its
harness: sign-ins and session history stay behind, as do the folders a group shared on the Mac.
When any bot or group in the export is already on the server, nothing of it is imported.

A bot moved without its group: once it shows up on the Mac from the server, it takes its place in
its groups there again, and its earlier messages are still its own.

To move someone's bots off the server, export them with their groups into a folder the server's
account can write to, then import that export on the other server or Hub:

```
sudo -u noodled noodlectl export /tmp/moving --person Ada
```

They are archived on the server, so none runs in two places.

Noodle can also open the export window from a script with `open noodle://export`. When that
opens Noodle, its bots stay stopped until the window closes.

## Seeing what bots use

```
sudo -u noodled noodlectl usage
sudo -u noodled noodlectl usage --period month --by harness
sudo -u noodled noodlectl usage --from 2026-11-01 --to 2026-11-30 --person Ada --by bot
```

`noodlectl usage` shows the tokens the server's bots used over the last 7 days, and their cost
where the harness reports it, and how many tasks they completed. It's broken down by person, largest first, or by bot, harness, login profile or
model with `--by`. Under it is each person's use of their plan's token limit, and whose bots are
paused until it resets. `--period day` and `--period month` show today and the last 30 days, and
`--from` and `--to` any days you choose. `noodlectl harness` shows each login's own usage limits.

## Telling everyone something

```
sudo -u noodled noodlectl notify --everyone "Maintenance tonight 22:00–23:00: the server restarts."
```

A notice reaches people in their conversations, as a line from the server, and wakes their bots
with it, marked as yours rather than a request, so they can finish or save their work. Send it to
`--everyone`, or to particular people (`--person`), groups (`--group`) or bots (`--bot`).

The server keeps no schedule of its own. To warn ahead of maintenance, let cron send each notice,
such as in `/etc/cron.d/noodled-maintenance`:

```
0 22 4 12 *  noodled  noodlectl notify --everyone "Maintenance tomorrow 22:00–23:00: the server restarts."
0 21 5 12 *  noodled  noodlectl notify --everyone "Maintenance in an hour, 22:00–23:00."
0 22 5 12 *  noodled  noodlectl notify --everyone "Maintenance starting now. Save your work; back by 23:00."
```

## Computers

Noodle Server Computer is a download of its own, for Linux on
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Computer-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Computer-linux-x86_64.tar.gz),
released with Noodle Server. It runs computers for the people on your server: they make their own
from Noodle and give them to their bots, as with Noodle Computer on a Mac. Windows and
[Linux](#linux-computers) computers need a machine with KVM, on either processor, containers need
an Arm machine with KVM for now, and [macOS](#macos-computers) computers need an Apple silicon Mac
running Linux. It also runs the computers you add, such as one you reach over SSH.

It brings what its computers run on. These steps are for Ubuntu 24.04; elsewhere, install the same
packages. Install the few things it uses from the system:

```
sudo apt install curl libcurl4t64 libxml2 bzip2 e2fsprogs xorriso wimtools libarchive-tools gpgv ubuntu-keyring
```

Give it an account of its own and put it in place:

```
tar xzf Noodle-Server-Computer-linux-*.tar.gz
sudo useradd --system --no-create-home --shell /usr/sbin/nologin ncomputerd
sudo rm -rf /usr/local/lib/ncomputerd && sudo cp -r ncomputerd /usr/local/lib/
sudo ln -sf /usr/local/lib/ncomputerd/ncomputerd /usr/local/lib/ncomputerd/ncomputerctl \
    /usr/local/lib/ncomputerd/ncomputer /usr/local/bin/
sudo cp -R ncomputerd/share/. /usr/local/share/
sudo install -D -m 644 ncomputerd/ncomputerd.yaml /etc/ncomputerd/ncomputerd.yaml
sudo install -m 644 ncomputerd/ncomputerd.service /etc/systemd/system/
echo net.ipv4.ip_forward=1 | sudo tee /etc/sysctl.d/90-ncomputerd.conf && sudo sysctl --system
sudo systemctl daemon-reload && sudo systemctl enable --now ncomputerd
```

Containers reach the network through the server, which is why it forwards their traffic. To
update, run the same commands from the new download, except the one that installs the
configuration, then restart it with `sudo systemctl restart ncomputerd`. Computers keep running
while it restarts.

Then tell Noodle Server where it is, in `/etc/noodled/noodled.yaml`, and restart Noodle Server:

```
computers:
  socket: /run/ncomputerd/ncomputerd.sock
```

Everyone may then make as many computers as they like, of any kind. To limit that, give a plan
its own:

```
plans:
  Family:
    computers:
      limit: 2
      types: [windows, shell]
```

The kinds are `windows`, `macos`, `ubuntu-24.04` for Linux, and `desktop` and `shell` for containers.

To turn computers off for everyone, for a while or for good, add `enabled: false` under
`computers:`; to leave them out of one plan, add it under that plan's `computers:` instead.
People keep their computers for when they're back, but meanwhile neither they nor their bots can
use them. A plan can't turn computers on when the server has them off.

```
computers:
  enabled: false
  socket: /run/ncomputerd/ncomputerd.sock

plans:
  Guests:
    computers:
      enabled: false
```

Use the runtime from the same Server Computer download. It blocks access to services that listen
only on the server’s loopback interface. After updating, **stop each running virtual machine and
start it again**. Restarting inside the guest keeps the old runtime running.

With networking on, virtual machines can still reach services on the local network, including
those the server itself offers there. Use a separate network if those services should stay private.

### Linux computers

A new Ubuntu base needs `gpgv` and Canonical’s cloud image keyring at
`/usr/share/keyrings/ubuntu-cloudimage-keyring.gpg`. Ubuntu’s `ubuntu-keyring` package
supplies this file. On other distributions install the same keyring from a trusted package.

A Linux computer is a whole Ubuntu 24.04 system with its own desktop, as on a server of its own,
where bots can install software and run services. The first one anyone makes downloads Ubuntu and
its desktop, about 1.5 GB, and sets them up by itself, which takes about 15 minutes; nobody needs to
be at a screen. Later computers reuse that installation. A Linux computer starts with 4 processors, 4 GB
of memory and a 64 GB disk, and its disk can grow. Updates are left to whoever uses it.

### macOS computers

On an Apple silicon Mac running [Asahi Linux](https://asahilinux.org), the arm64 download also runs
macOS computers. The Mac needs Asahi's graphics driver for Vulkan, which Asahi Linux installs, and
either Linux 7.3 or later or, on an older kernel, this added to the kernel's command line, so a
computer's screen fits in the memory it shares with the Mac's graphics:

```
udmabuf.size_limit_mb=2048
```

The first macOS computer anyone makes downloads macOS from Apple, about 26 GB, and sets it up by
itself, which takes about ten minutes more; nobody needs to be at a screen. Each one after it is
ready in about a minute. A macOS computer has 4 processors, 6 GB of memory and a 96 GB disk, and
only the disk's size cannot change. Two can run at once, as Apple's licence lets one Mac run two
copies of macOS besides its own; a third cannot start until one of them stops. macOS does not update
itself in them: a newer release of Noodle Server Computer brings newer macOS for the computers made
after it.

### Watching a computer

When someone opens a computer to watch it and use it themselves, ncomputerd shows it with
OpenH264 Video Codec provided by Cisco Systems, Inc. It downloads the codec from Cisco the first
time someone watches, and keeps it. To keep it from downloading or using the codec, set this in
`/etc/ncomputerd/ncomputerd.yaml`; computers then show no live view, and bots use them as before:

```
openh264: false
```

### Lending computers

A computer you add yourself, such as an SSH computer added with `ncomputerctl add`, is nobody's
until you lend it to someone:

```
sudo -u noodled noodlectl computer
sudo -u noodled noodlectl computer lend "Build box" --to Ada
sudo -u noodled noodlectl computer return "Build box"
```

Once lent, the computer is Ada's as if Ada had made it: it shows in Noodle and Ada can give it to
their bots. A computer someone already has is not lent to anyone else until you take it back.

## Noodlets

Noodle Server Applet is a download of its own, for Linux on
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Applet-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Applet-linux-x86_64.tar.gz),
released with Noodle Server. It runs the noodlets bots make, small apps and games, so bots can
build, run and test them as with Noodle Hub on a Mac, and people can watch one live from Noodle.
Noodlets that ask for permissions, such as the camera or the microphone, don't run on a server.

It brings the web engine noodlets run in. These steps are for Ubuntu 24.04; elsewhere, install the
same packages. Install the few things it uses from the system:

```
sudo apt install curl libcurl4t64 bzip2 bubblewrap libegl1 libgl1 libgles2 libegl-mesa0 \
  libgl1-mesa-dri libgbm1 fonts-dejavu-core fontconfig-config
```

Unpack the download:

```
tar xzf Noodle-Server-Applet-linux-*.tar.gz
```

On Ubuntu 24.04, follow [AppArmor on Ubuntu 24.04](#apparmor-on-ubuntu-2404) for `nappletd`.

Give it an account of its own and put it in place. It works only from `/usr/local/lib/nappletd`:

```
sudo useradd --system --no-create-home --shell /usr/sbin/nologin nappletd
sudo rm -rf /usr/local/lib/nappletd && sudo cp -r nappletd /usr/local/lib/
sudo ln -sf /usr/local/lib/nappletd/nappletd /usr/local/bin/
sudo install -D -m 644 nappletd/nappletd.yaml /etc/nappletd/nappletd.yaml
sudo install -m 644 nappletd/nappletd.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now nappletd
```

To update, run the same commands from the new download, except the one that installs the
configuration, then restart it with `sudo systemctl restart nappletd`. Noodlets that were open
close, and bots can open them again.

Then tell Noodle Server where it is, in `/etc/noodled/noodled.yaml`, and restart Noodle Server:

```
applets:
  socket: /run/nappletd/nappletd.sock
```

Noodlets without the local network permission need direct internet access to load web pages.
See [Browsers](#browsers) if your server uses a company proxy.

People can open a noodlet on their own device, or choose Run on Hub to run it on the server and
watch it live, which uses the server's processor and memory. To keep noodlets to people's own
devices, turn that off for everyone, or for the people on a plan:

```
applets:
  run-on-hub: false

plans:
  Guests:
    applets:
      run-on-hub: false
```

A plan can't allow it when the server doesn't. Bots still build and test their own noodlets on the
server either way.

To turn noodlets off altogether, for everyone or for the people on a plan, add `enabled: false`
under `applets:` instead. Bots then make no noodlets, and the server runs none for those people.
A plan can't turn noodlets on when the server has them off.

```
applets:
  enabled: false

plans:
  Guests:
    applets:
      enabled: false
```

When someone watches a noodlet live, or a bot records one, nappletd uses OpenH264 Video Codec
provided by Cisco Systems, Inc., which it downloads from Cisco the first time, as Noodle Server
Computer does. To keep it from downloading or using the codec, set this in
`/etc/nappletd/nappletd.yaml`; noodlets then show no live view and can't be recorded, and bots use
them otherwise as before:

```
openh264: false
```

## Browsers

Noodle Server Browser is a download of its own, for Linux on
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Browser-linux-arm64.tar.gz)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-Browser-linux-x86_64.tar.gz),
released with Noodle Server. It keeps the browsers people make in Noodle and lend to their bots,
as Noodle Browser does for Noodle Hub on a Mac, with their sign-ins, history and downloads, and
people can watch a browser live from Noodle.

It brings the web engine its pages run in. These steps are for Ubuntu 24.04; elsewhere, install the
same packages. Install the few things it uses from the system:

```
sudo apt install curl libcurl4t64 bzip2 bubblewrap libegl1 libgl1 libgles2 libegl-mesa0 \
  libgl1-mesa-dri libgbm1 fonts-dejavu-core fontconfig-config
```

Unpack the download:

```
tar xzf Noodle-Server-Browser-linux-*.tar.gz
```

On Ubuntu 24.04, follow [AppArmor on Ubuntu 24.04](#apparmor-on-ubuntu-2404) for `nbrowserd`.

Give it an account of its own and put it in place. It works only from `/usr/local/lib/nbrowserd`:

```
sudo useradd --system --no-create-home --shell /usr/sbin/nologin nbrowserd
sudo rm -rf /usr/local/lib/nbrowserd && sudo cp -r nbrowserd /usr/local/lib/
sudo ln -sf /usr/local/lib/nbrowserd/nbrowserd /usr/local/bin/
sudo install -D -m 644 nbrowserd/nbrowserd.yaml /etc/nbrowserd/nbrowserd.yaml
sudo install -m 644 nbrowserd/nbrowserd.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now nbrowserd
```

To update, run the same commands from the new download, except the one that installs the
configuration, then restart it with `sudo systemctl restart nbrowserd`. Open tabs close; browsers
keep their sign-ins, history and downloads.

Tell Noodle Server where it is, in `/etc/noodled/noodled.yaml`, and restart Noodle Server:

```
browsers:
  socket: /run/nbrowserd/nbrowserd.sock
```

To limit how many browsers each person on a plan keeps:

```
plans:
  Guests:
    browsers:
      limit: 2
```

To turn browsers off, for everyone or for the people on a plan, add `enabled: false` under
`browsers:`. People keep their browsers for when they are back, but meanwhile neither they nor
their bots can use them. A plan can't turn browsers on when the server has them off.

```
browsers:
  enabled: false

plans:
  Guests:
    browsers:
      enabled: false
```

On Linux, pages restricted to the public web in Browser and Applet need direct internet access.
These pages do not use a company proxy set with `http_proxy` or `https_proxy`. If your
installation previously used a system proxy, these pages will no longer load on a network
that requires it.

Pages in its browsers reach the internet, but not the server itself or its local network. To let
them, set this in `/etc/nbrowserd/nbrowserd.yaml` and restart nbrowserd:

```
local-network: true
```

When someone watches a browser live, nbrowserd uses OpenH264 Video Codec provided by Cisco
Systems, Inc., which it downloads from Cisco the first time, as Noodle Server Computer does. To keep
it from downloading or using the codec, set `openh264: false` there too; browsers then show no live
view, and bots use them otherwise as before.

## On a Mac

Noodle Server also runs on a Mac with Apple silicon and macOS 26 or later, in a Terminal window,
while you are signed in to the Mac. Each bot works in a sandbox of its own there too. To run the
Hub from the menu bar instead, with computers, browsers, noodlets and calls, use
[Noodle Hub](../Hub/README.md).

Download [Noodle Server for the Mac](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-macos-arm64.zip)
and unzip it. Install Claude Code, Codex or both with their own installers rather than npm, then
put the example configuration where the server reads it:

```
mkdir -p ~/Library/Application\ Support/Noodle\ Server
cp noodled/noodled.yaml ~/Library/Application\ Support/Noodle\ Server/
```

Edit it as above, naming each harness by its full path, such as `/Users/ada/.local/bin/claude`.
The server keeps its data beside the file, in `Data`. Then check it, sign in and start it:

```
noodled/noodlectl check
noodled/noodlectl harness login claude-code
noodled/noodled run
```

The server runs until you press Control-C. Invite people from another window with
`noodled/noodlectl user invite Ada --qr`. Setup is for Linux only.

## On Windows

Noodle Server also runs on Windows 10 and 11, on arm64 or x86_64, in a PowerShell window, while
you are signed in. Its sandbox is lighter than on Linux and the Mac for now: a bot writes only in
its own folder, but can read what your account can.

Download it for
[arm64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-windows-arm64.zip)
or [x86_64](https://github.com/pdparchitect/noodle/releases/download/server-latest/Noodle-Server-windows-x86_64.zip).
The ZIP holds a `Noodle Server` folder with `noodled.exe`, `noodlectl.exe` and everything they need; keep its files
together. Install Claude Code, Codex or both with their own installers rather than npm; Claude Code
also needs [Git for Windows](https://git-scm.com/downloads/win). Then, in PowerShell, unpack the
server and put the example configuration where it reads it:

```
Expand-Archive "$HOME\Downloads\Noodle-Server-windows-*.zip" "$env:LOCALAPPDATA\Programs"
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\Noodle Server"
Copy-Item "$env:LOCALAPPDATA\Programs\Noodle Server\noodled.yaml" "$env:LOCALAPPDATA\Noodle Server"
```

Edit it as above, naming each harness by its full path, such as
`C:\Users\Ada\.local\bin\claude.exe`. The server keeps its data beside the file, in `Data`. Then
check it, sign in and start it:

```
cd "$env:LOCALAPPDATA\Programs\Noodle Server"
.\noodlectl check
.\noodlectl harness login claude-code
.\noodled run
```

After configuring network access, devices use the UDP ports you selected. For port 38415,
to let them through Windows Firewall, run this once in
PowerShell opened as administrator:

```
New-NetFirewallRule -DisplayName "Noodle Server" -Direction Inbound -Protocol UDP -LocalPort 38415 -Action Allow
```

The server runs until you press Control-C. Invite people from another window with
`.\noodlectl user invite Ada --qr`. `noodled.exe` is not signed yet, so when you first start it from
Explorer, Windows SmartScreen asks first: choose **More info**, then **Run anyway**. Starting it
from PowerShell, as above, does not ask.
