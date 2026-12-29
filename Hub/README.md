# Noodle Hub

[![macOS 26 DMG](https://img.shields.io/badge/macOS_26-DMG-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/hub-latest/Noodle-Hub-arm64.dmg)

Noodle Hub runs bots on an always-on Mac so the people you pair with it can use them.
It lives in the menu bar and keeps its bots and conversations apart from Noodle's
own. Its menu bar item pairs a new device, opens Usage, Logs and Settings, and quits the Hub.
Quitting asks first, since devices cannot reach the Hub until it opens again. Usage shows
token use and cost for the Hub's bots, by bot, user, harness or model, for everyone or one user. The first launch opens on a welcome that ends in
pairing your first device.

The same Hub also runs without a window, on Linux, the Mac and Windows, as
[Noodle Server](../Server/README.md).

In Settings, Users lists the people who can use the Hub, and Plans decides which
harnesses each plan lends. Every user is on one plan. New users start on Default,
which lends nothing until you add harnesses to it.
A bot on a model its owner's plan no longer lends can't answer. The plan's editor lists
such bots: choose Change Model… to move one to a model the plan lends, or Move All to…
for every one on that harness. Bots marks them "model not lent", with Change Model… too.
Computer types in the plan's editor limits the kinds of computer its users can make, such
as Shell only; computers they already have keep working.
Run on Hub in the plan's editor decides whether its users can run noodlets on this Mac and watch
them live, or only on their own devices. Allow Run on Hub under Plans turns it off for everyone.
Computers, Browsers and Noodlets, in the same places, leave any of them out altogether; people
keep their computers and browsers for when they are back.
Turning it off also ends any noodlet they are watching here.
Turn on Suspended in a user’s actions menu to stop their bots and block their devices
without deleting their data. Turn it off to restore access with the same plan and paired devices.

To pair a device, choose Pair… in the menu bar menu, or Invite next to a user, and open
the link in Noodle on that Mac, or choose Join under Noodle Hubs in Noodle's Settings > Hub
and paste the link
or scan the QR code. The invitation works once and expires
after 15 minutes. People can also pair more of their own devices from Noodle on their
phone, unless you turn off Can Pair Devices in their actions menu in Users. Users marks the devices connected now,
and a device that leaves the Hub in Noodle is removed from it.
Turn on Admin in the same menu to let someone manage the other users from Users next to
the Hub in Noodle's Settings > Hub: add, rename and remove people, change their plan and
whether they can pair devices, and invite or remove their devices. Admins cannot change
themselves or other admins; only the Hub's Settings can. An admin can still pair a device
of their own as anyone who is not an admin, so make only people you trust admins.
Admins can also suspend and restore regular users from Users in Noodle Mobile.
Logs in the menu bar menu lists, for 90 days, who added, changed or removed users,
made invitations and paired or removed devices, here or from a device, and every attempt
the Hub refused; choose a person to see only what concerns them. Network shows how many people
are connected and the addresses invitations carry. To reach the Hub away from home,
Open Port on Router asks your router, through UPnP or NAT-PMP, to forward the Hub's UDP
port, and paired devices learn the router's public address the next time they connect at
home. If the router cannot, forward UDP port 38415 yourself, or use Add Address to record
a domain or other address that reaches the Hub from outside your network. Largest File
sets the biggest file people can send to their bots, 100 MB unless you change it.

People who joined can keep bots on the Hub from Noodle, on the harnesses their plan
lends. Those bots run here and keep their conversations here, and use the tool connections
their owner adds and signs in to from Noodle, which stay on this Mac, and the computers and
browsers their owner makes in Noodle Computer and Noodle Browser here. Settings > Bots lists
them with their heartbeat, access and archived switches; click a bot's picture for its folder, its
activity and New Session, which starts it with a fresh context. Settings > Groups lists every group
with its owner and bots, and can archive one. Settings >
Conversation chooses how messages reach busy bots and when idle bots start a new session.
Settings > Tools keeps the Hub's image models: download them, pick the default and remove them
there. Every person's bots share them; each bot gets Image Generation from its owner's device.
