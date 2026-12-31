# Noodle Applet

[![macOS 15 DMG](https://img.shields.io/badge/macOS_15-DMG-0A84FF?logo=apple&logoColor=white)](https://github.com/pdparchitect/noodle/releases/download/applet-latest/Noodle-Applet-arm64.dmg)

Noodle Applet is a macOS companion to Noodle for tools, websites,
experiments and games. Each one is a noodlet: software your bots write
and you open like an app. In Finder a noodlet looks like a single document.

## Get it

Download Noodle Applet from the
[`applet-latest` release](https://github.com/pdparchitect/noodle/releases/tag/applet-latest).
It needs macOS 15 or later. Once it is installed, your bots in Noodle can use it
straight away; remove it and they stop. Noodle does not open Applet until a bot
needs it or you open it yourself.

## The library

Opening Noodle Applet shows your library of noodlets. The **All**, **Recently
Opened**, **Pinned** and **Hidden** tabs sort them, with those made or changed last
first. Drag the cards in **Pinned** into the order you want. When noodlets say what kind they are,
such as games or productivity, a **Categories** section lists each kind that has
one. Right-click a noodlet's card to pin it,
hide it, or reveal its files in Finder. A noodlet a bot makes appears in the
library once it opens in a window.

To take a noodlet out of the library, right-click it and choose **Remove from
Library**: its files stay where they are, and what it saved is deleted. Opening
it again adds it back. **Move to Trash** deletes the noodlet itself.

To add a noodlet you already have, choose **File → Open Noodlet…** or double-click
it in Finder. If you delete it later, it leaves the library too. Press Space on a
noodlet in Finder for a quick preview; open it in Applet for the full, interactive
version with its saved data.

Each noodlet has an icon: a symbol in a colour and a style, or one drawn for it. The styles are plain, pattern,
toy and poster. Ask your bot to change it.

Applet can also sit in the menu bar. Turn this on in the General settings.

## Install noodlets from GitHub

Choose **Install in Noodle Applet** in a noodlet's README on GitHub, then **Install in Noodle Applet**
on the page it opens. If the README says **Play in Browser** or **Try in Browser** instead, that page also
lets you use the noodlet right there. Applet shows what the noodlet is, who it is from and what it will ask to use, and adds it
only when you agree. Noodle does not check these noodlets, so install only from people you trust.
You get a copy of your own that never changes by itself. To also give it
[an app of its own](#make-a-noodlet-an-app), turn on **Add to Applications** before you install.

Two to try:

| | |
| --- | --- |
| **Backdrop** turns a screenshot into a picture worth sharing. | [![Install in Noodle Applet](https://get.usenoodle.app/button.svg)](https://get.usenoodle.app/github/pdparchitect/noodle/Applet/Examples/Backdrop) |
| **Orbit Hop** is a one-button game of leaping between planets. | [![Play in Browser](https://get.usenoodle.app/button-play.svg)](https://get.usenoodle.app/github/pdparchitect/noodle/Applet/Examples/OrbitHop) |

To offer one of yours, put its files at the top of a public repo, or in a folder of one, and add this
to the README with your own names. Leave out `/FOLDER` when it is at the top:

```markdown
[![Install in Noodle Applet](https://get.usenoodle.app/button.svg)](https://get.usenoodle.app/github/OWNER/REPO/FOLDER)
```

Include a picture named `preview.png` to show on the page and wherever the link is shared, or put it at
`.github/preview.png` to keep it out of the noodlet's own files. A short video at `.github/preview.mp4`,
up to 5 MB, plays on the page in its place. With
`"web": true` in its `noodlet.json`, people can try it on the page before they install it: use this only for
a noodlet that needs nothing but its own files and an ordinary browser. Phones and tablets show its picture
instead, unless it also has `"touch": true`, for one where everything works by touch. List the files it can't
start without under `"assets"`, such as `"assets": ["game.wasm", "data/level1.pak"]`, and the page downloads
them, with a progress bar, before it starts. Its button can then be
`button-play.svg`, **Play in Browser**, or `button-try.svg`, **Try in Browser**. A noodlet can
have up to 2,000 files and 200 MB. Applet publishes files of up to 40 MB each. Files kept in Git LFS can't be installed.

## Publish noodlets to GitHub

Connect your account in **Settings → Publishing**, then right-click a noodlet, or open the File menu
while it is open, and choose **Publish to GitHub…**. Applet shows the page it will make and every file
that will go public, warns about anything that looks like a password or key, and publishes only when you
choose **Publish**. What the noodlet has saved, its secrets and its hidden files never go.

To keep a noodlet from being published at all, right-click it and choose **Private**, or ask your bot to
mark it. Use it for personal noodlets and ones with other people's work in them, such as a game's disc
image. **Publish to GitHub…** then says it can't be published. Marking one you published before doesn't
remove it from GitHub; delete its repo there.

To leave out more, such as notes or the originals of its artwork, name the files in a `.gitignore` in the
noodlet's folder, or in its `noodlet.json`, or ask your bot to:

```json
"ignore": ["notes.txt", "art/source/", "*.psd"]
```

Both take the same patterns, and `noodlet.json` has the last word: `"!dist/"` publishes a folder that
`.gitignore` leaves out. A file you ignore after publishing it is removed from the repo the next time you
publish, though the repo's history keeps it.

The page shows the noodlet's icon, a picture of its window, its controls and what it asks to use, with an
Install button to share. To say more, ask your bot to write a README for the noodlet, or edit the page on
GitHub. Each publish updates only the parts marked as written by Noodle Applet, and the rest once the
noodlet's own README changes; delete those marks on GitHub to keep the whole page as you wrote it.

After you or your bot change the noodlet, choose **Publish Changes…** to send what is new. **Published**
in the sidebar lists the noodlets you published, and **Changed** those that have something new to send,
or whose page on GitHub a newer Applet would write differently. Your bots can't publish, and never see
your GitHub sign-in.

After you publish, Applet opens X in your browser with a post about the noodlet and its install link, for
you to change and send, or close. Turn off **Draft a post on X** when you publish to skip it once, or turn
it off for good in **Settings → Publishing**. To post about it again, right-click it and choose
**Share on X**.

## Open noodlets from anywhere

Press **⌘Space** and type a noodlet's name to open it from Spotlight. Right-click Applet
in the Dock for your pinned and recent noodlets. In Shortcuts, use the **Open Noodlet**
action to give a noodlet a keyboard shortcut or open it with Siri.

Noodlets you hide are left out, and so are those made by Noodle Hub's bots.

### Make a noodlet an app

Right-click a noodlet, such as a player or a game, and choose **Add to Applications**, or
choose it from the File menu while the noodlet is open. It gets its own app in the Applications
folder of your home folder, with its own name, icon and place in the Dock. The app follows the
noodlet when your bot changes it, and saves to the same data. It needs Noodle Applet installed.

Right-click the app in the Dock for the noodlet's own commands, such as Play or Next in a
player, without bringing its window to the front. Your bot chooses which ones appear there.

macOS asks for each app's own permissions, such as the camera, and may ask again after
an update to Noodle Applet.

**Apps** in the sidebar lists the noodlets that have one. **Remove from Applications** moves the
app to the Trash and keeps the noodlet and its data. Deleting the noodlet removes its app too.

## Play on a TV

A noodlet can play full screen on another display, such as an Apple TV or a
TV that supports AirPlay. First add the TV as a separate display: choose
**File → Play On → Add TV or Display**, then pick the TV from the add menu in
Displays settings. Then, with the noodlet in front, choose the TV from
**File → Play On**, in Applet or in the noodlet's own app. You can also right-click a
running noodlet's card in the library. To end it, choose **Bring Back to This Mac** or leave full screen.
Keyboards, mice and trackpads stay connected to the Mac.

A noodlet whose window can be resized fills the TV. One made at a fixed size,
such as a game, keeps its shape: it is scaled up as far as it fits and centred,
with black around it.

## Keep a noodlet in view

Some noodlets, such as players and games, have a mini window that floats over your
other apps. With the noodlet in front, choose **Window → Mini Player**. It carries on
where it was, and you can still click it and type in it. Drag it by its top edge.
Point at it to show **Close** and **Expand**, which brings back the full window.

Some, such as music players and timers, keep running when you close their window. Open
the noodlet again to bring the window back, or click its icon in the Dock if it has its own app.
To end it, right-click it in the library and choose **Stop**, or quit its app.

## What bots can do

Bots build noodlets, open and use them, take screenshots, and record short videos
of them with sound. A noodlet running out of sight stays silent; only one in front
of you plays sound. Recording a noodlet never asks for screen recording access.

A bot can share a noodlet in a conversation as a link. Clicking the link opens the
live noodlet in Applet, with full interaction and saved data, or brings its window
forward if it is already open. Links point to the noodlet on this Mac; they are not
copies you can send elsewhere.

Bots use Applet through their applet tool in Noodle or Noodle Hub.

## Permissions and privacy

Any noodlet can reach the internet. One that needs the microphone, camera, speech
recognition, screen capture, Bluetooth or devices on your local network, such as a TV or a
router, asks you once before it starts, and then macOS asks for Noodle Applet as a whole.
If you decline, the noodlet does not open. A new screen recording grant takes
effect after Applet restarts.

A noodlet with Bluetooth can connect to Bluetooth Low Energy devices, such as heart rate
monitors, sensors and lights. It shows a list of what is nearby, and reaches only the
device you choose, until you close the noodlet.

In Settings:

- **Permissions** shows what macOS allows Noodle Applet to use. Choose **Allow**
  beside a permission or **Allow All** to see the remaining requests one at a time.
  If you refused access, choose **Open System Settings** to change it. Local Network
  access can only be checked there. Quit and reopen Applet after allowing Screen Recording.
  Apps added to Applications ask macOS separately.
- Under **Noodlets**, each noodlet still needs your permission. Choose **Remove**
  to take it back so the noodlet asks again.
- **Secrets** lists the names of keys and tokens each noodlet has saved, never
  their values, and removes them. A noodlet can only reach its own secrets.
- **Storage** shows how much each noodlet takes, its files, saved data and cache, largest
  first, and removes its saved data. It also sets how much each
  noodlet may keep of what it downloads from the web, and clears that.

## Updates

Choose **Applet → Check for Updates**, or use **Settings → Update**.
**Help → Noodle Applet Help** opens the project page.

See [release preparation](RELEASING.md) and the [changelog](CHANGELOG.md).
