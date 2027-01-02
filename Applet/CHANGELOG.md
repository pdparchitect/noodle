# Changelog

## [Unreleased]

## [0.44.2] - 2027-01-02

### Changed

- Play shows the categories without the names of the shoulder buttons. The buttons still switch between them.
- Updated the noodlet code shared with the other apps.

## [0.44.1] - 2027-01-02

### Fixed

- In longer noodlet recordings, sound no longer drifts out of sync with the picture after the page freezes.

## [0.44.0] - 2027-01-01

### Added

- Noodlets can save personal data separately from shared data. A bot testing a noodlet gets its own test saves.
- Someone watching a noodlet live through a shared Hub gets their own page, with the same personal saves as on their phone. After a dropped connection the page stays ready for two minutes.
- Open noodlets can refresh when their data changes on the Hub or another device, and catch up after reconnecting.

### Fixed

- Opening a noodlet while another device checks for updates no longer causes an unnecessary full download.
- A noodlet that stores nothing under a name with `noodle.storage.set` can read that name again, as `null`, instead of failing each time.

## [0.43.0] - 2027-01-01

### Added

- When a bot opens a noodlet, its owner can answer Applet’s question from a phone or tablet paired directly with the Mac. macOS still asks for system permissions on the Mac.
- A phone updates a noodlet it already has by downloading only what changed, not the whole noodlet again.
- Noodlets can request a light tap, a confirmation or a short pattern of vibrations on devices that support haptics.
- Paste plain text into a focused field while watching a noodlet live.

### Changed

- Opening a large noodlet from a phone is much faster when nothing changed, as its files are no longer all read again.
- In Play, the Noodle logo sits beside the tabs. Press the controller’s shoulder buttons to switch categories and return to the last card you chose in each.
- Bots now give new games familiar controller labels by default and explain the actions in the game.

### Fixed

- If you need time to answer a permission request, the bot can continue other work. Open the noodlet in Library to bring the same question forward. Allow then opens the noodlet in front of you. Closing the session withdraws the request.
- Moving back up to the first row or the tabs in Play brings the whole top row into view.

## [0.42.0] - 2027-01-01

### Added

- Noodle can play a noodlet’s preview video on its conversation card while the same preview is available.
- Settings → Permissions shows what macOS allows Noodle Applet to use, separately from what you allow each noodlet. Ask for access one permission at a time or choose Allow All. When macOS blocks a noodlet, open System Settings from the message.

### Changed

- Play shows only games and other noodlets with controller support. Switch categories using the tabs, which appear only when there’s more than one category. Games without controller support still open from the Library.
- Select or point to a game in the Library to see if it lacks controller support.
- If a noodlet finds no Bluetooth devices after ten seconds, the picker suggests what to check and keeps looking.

## [0.41.0] - 2026-12-31

### Added

- Choose **Window → Play** to browse this Mac’s games and other noodlets full screen. Use a controller, keyboard or mouse. During a game, press View on Xbox or Create on DualSense to return to the same tile. On controllers without that button, hold Menu for one second. Press Esc on the keyboard. If the game uses Esc for its own menu, hold Esc for one second.

### Fixed

- Applet stops publishing to GitHub if it can’t check the privacy setting in `noodlet.json` and tells you why.

## [0.40.0] - 2026-12-31

### Added

- **Private** in the library lists the noodlets marked private.

### Fixed

- The sound in a recording of a noodlet that draws slowly lasts to the end. It could jump back, and stop before the picture did.
- When GitHub refuses a file while you publish a noodlet, Applet names the file, its size and GitHub’s reason. It only said that GitHub couldn’t answer.
- Applet says a file is too large for GitHub before you publish, not after uploading for a while. The most is 40 MB for each file, and bots now know to compress or split larger ones.

## [0.39.0] - 2026-12-30

### Added

- Noodle’s new Library lists your noodlets by category, with the ones you opened last first, and plays their preview videos. Those you hide here stay out of it.
- A noodlet a bot shows you is in the library at once, before you first open it.
- A noodlet made for touch can be played on its install page from a phone too. Ask your bot to say so in the noodlet, with `"touch": true` beside `"web": true` in its `noodlet.json`. Phones show other noodlets’ pictures instead.
- A noodlet played in the browser from its install page can download the files it needs before it starts, with a progress bar, and browsers keep them for next time. Ask your bot to list them in one you have already published, then publish the changes.
- Mark a noodlet as private, so it can’t be published by mistake: right-click it and choose **Private**, or ask your bot to. Choosing Publish to GitHub… then says it can’t be published. Bots mark personal noodlets, and ones with other people’s work in them such as a game’s disc image, themselves.

### Changed

- Bots can record a noodlet for up to 5 minutes, not 1. Without a length, a recording still lasts 30 seconds.
- With Show in Dock off, Noodle Applet is now in the Dock while a noodlet or any other window is open, so it has its menu bar and is in the app switcher like any other app. It leaves the Dock when you close the last one. With one noodlet open, the icon is that noodlet’s own.

### Fixed

- The sound of a noodlet’s recording stays with its picture. It ran ahead, more the longer the recording, when the Mac was busy.

## [0.38.0] - 2026-12-30

### Added

- A noodlet can show the files it saves in Finder when you click a button in it, so you can copy files in or out. It only shows them, never opens them. Ask your bot to add this to a noodlet.
- Rest the pointer on a noodlet in the library to play its preview video, when it has one. It stays still when Reduce Motion is on.
- Right-click a noodlet in the library and choose Quick Look to see its preview video or image larger, or copy either and paste it into Finder, a message or a document.
- Once a noodlet is published, its preview video plays there, with a button to copy the video or the preview image into a post about it.
- The menus a noodlet adds to the menu bar can have submenus, such as Speed in a player. Ask your bot to add one. Versions of Applet before this one can’t open a noodlet that has them.
- When a noodlet plays music or a video, the Mac’s Now Playing shows the noodlet’s own icon. A noodlet can show the title and cover of what is on instead: ask its bot to add it.
- You can cancel while a noodlet is being published. What is on GitHub stays as it was.
- Publishing to GitHub leaves out the files a noodlet’s `.gitignore` names, and any listed under `ignore` in its `noodlet.json`, such as notes or the originals of its artwork. If you published one before, publishing again removes it from the repo.

### Changed

- What a bot’s test runs saved in a noodlet you have never opened is deleted when Applet opens, so it no longer piles up in Settings → Storage. What a noodlet saved any other way stays.
- Settings → Storage deletes what removed noodlets left behind when you open it, not only when Applet starts.
- Closing a noodlet’s window in Applet always stops it, so nothing plays on out of sight. To keep a player or timer running with its window closed, add it to Applications: its own app stays in the Dock.
- In Settings, Publishing comes right after General.
- Recently Opened in the sidebar is called Recent again.
- A link to install a noodlet you already have, such as one you published, offers to open it instead of installing a second copy.

### Fixed

- A noodlet kept off your local network is kept off it however a local address is written.
- What a noodlet on a USB or network drive saved stays while the drive is disconnected, and so does its own app.
- Settings no longer calls a noodlet Removed Noodlet when a bot has only tested it. It shows its name and icon, and you can open it.

## [0.37.0] - 2026-12-29

### Added

- When you install a noodlet from GitHub, turn on Add to Applications to give it an app of its own at the same time. It then opens in that app.
- A published noodlet’s link now shows a card with its picture, icon, name and an Install button wherever you share it, such as on X. Clicking the card opens the noodlet’s install page. Noodlets you have already published get one the next time you publish their changes.
- A noodlet’s install page can play a short, silent video of it. Your bot’s noodlet is filmed in slow motion for 5 seconds when the bot presents it, or the bot can give a picture and a video of its own, such as a poster and a trailer. You see the video before you publish and choose whether to include it.
- Bots can script what a noodlet does in a video, so every jump, tap and turn lands at the right moment, in trailers and in the video on its install page.
- Anyone can try a noodlet in their browser from its install page, on any computer or phone, before installing it. Your bot decides which noodlets work there: ask it to make one you have already published playable on the web, then publish the changes.
- Share a published noodlet on X again: right-click it, or open the File menu while its window is open, and choose Share on X. Nothing is posted until you send it.
- Noodlets keep what they download from the web and use it again, so covers and pages they showed before come up faster. Each noodlet has a cache of its own, up to 256 MB, apart from what it saves. Change the limit, turn it off or clear it in Settings → Storage. Bots know how to use it; ask your bot to update a noodlet it has already made.
- Settings has a Companions tab for Noodle and Noodle Hub, where you can install or open them.
- Drag the cards in Pinned into the order you want. The menu bar and the Dock menu list them in the same order.

### Changed

- Search in the library is the system’s own search field. It stays open while it has text in it.
- Noodlets have livelier icons, in four styles: plain, pattern, toy and poster. Each noodlet gets a pattern or a poster from its title, and your bot can choose any of the four. Icons drawn for a noodlet stay as they are.
- When a new version of Applet writes a published noodlet’s GitHub page differently, the noodlet is listed under Changed until you publish it again, even if the noodlet is the same. After this update, that includes every noodlet you have published; if its page is already up to date, choosing Publish Changes clears it.
- Publishing puts the picture Applet took of a noodlet in the repo’s `.github` folder, beside its video, instead of among the noodlet’s own files. The next time you publish, one already there moves. A picture your bot made for the noodlet stays where it is.
- A published noodlet’s GitHub page shows its picture at full width, without a coloured background or window buttons drawn around it, and its description no longer leaves a word or two on a line of their own. The Publish window shows the same.
- The button on a published noodlet’s GitHub page is blue, so it is easier to see. For a noodlet that works in the browser it says Play in Browser, or Try in Browser if it isn’t a game, and opens the same page, where you can also install it.
- When you publish and only the noodlet’s GitHub page changed, the draft post on X no longer calls it a new version.
- Bots now know that a noodlet’s preview can be published, and choose and check the screen it shows before taking it.
- Permissions, Secrets and Storage in Settings show each noodlet’s icon, and let you open the noodlet or show it in the library. Secrets are listed under the noodlet they belong to.
- Storage counts everything a noodlet takes, its files, saved data and cache, and lists the largest first.
- The options in the Publish to GitHub window are switches instead of checkboxes.
- The library lists the noodlets made or changed last first, instead of by name.
- Recent in the sidebar is now called Recently Opened.
- A noodlet a bot is testing out of sight is stopped if it keeps freezing, 5 times in 30 seconds, as this could slow down your whole Mac. The bot is told why and how to fix it. Noodlets running on your own data are left alone, and so are recordings.
- Bots are told when a noodlet froze while they filmed it, and know to keep heavy drawing short.
- A noodlet’s install page has a new look and says what the noodlet will ask to use. If Noodle Applet isn’t on your Mac, it helps you get it first, then install the noodlet.

### Fixed

- Scrolling the library is smooth when noodlets have pictures of their windows. It used to stop briefly at each new row.
- Settings no longer freezes when you open it, change tabs or have noodlets running. With many noodlets it could stop for seconds at a time.

## [0.36.1] - 2026-12-29

### Added

- Published in the sidebar lists the noodlets you published to GitHub.

### Changed

- A published noodlet’s install page is now at get.usenoodle.app/github/OWNER/REPO. Links without github/ no longer work: publish the noodlet’s changes again to renew its Install button, and change the website link in its repo’s settings on GitHub.

## [0.36.0] - 2026-12-29

### Added

- Publish a noodlet to GitHub: right-click it, or open the File menu while its window is open, and choose Publish to GitHub. Applet creates a public repo for it, with an Install button to share, after showing you the page it makes and every file that will go public and warning about anything that looks like a password or key. Publish Changes sends what is new later, and Changed in the sidebar lists the noodlets that have some. Nothing is published until you choose Publish.
- A published noodlet’s page on GitHub shows its icon, a picture of its window, its controls and what it asks to use. Your bot can write the rest in the noodlet’s README. Each publish brings the page up to date and leaves what you wrote on GitHub alone, until the noodlet’s own README changes. The repo links to its install page.
- After you publish a noodlet or its changes, Applet opens a draft post about it on X in your browser. Nothing is posted until you send it. Skip it when you publish, or turn it off in Settings > Publishing.
- Connect your GitHub account in Settings > Publishing. Noodle’s GitHub app can use only the repos you choose and the ones it creates, and your bots never see the sign-in.
- Noodlets can be installed from a public GitHub repo, or from a folder in one, with a link. Applet shows what the noodlet is, where it comes from and what it can use, and adds it only when you choose Install. It is a copy of your own, with its own data, and never updates by itself.
- Add a noodlet to Applications, or remove it, from the File menu while its window is open.
- Apps in the sidebar lists the noodlets you added to Applications.
- Right-click a noodlet’s own app in the Dock for commands of its own, such as Play or Next in a player, even while its window is closed. Ask your bot to add them.
- A noodlet’s own app can play full screen on a TV or another display, as Applet’s windows can: choose File > Play On in it.

### Changed

- A noodlet’s right-click menu keeps related items together.
- The library’s cards no longer say HTML. A running noodlet says so on its picture.

### Fixed

- A noodlet that names the same permission twice opens and asks once. It used to quit Applet, and every open noodlet with it.
- A noodlet’s symbol sits in the middle of its icon. It was slightly off, most often to the left.
- A noodlet still playing on a TV when you quit opens next time where its window was on the Mac, not where it was on the TV.

## [0.35.0] - 2026-12-28

### Added

- Noodlets such as players and games can have a mini window that floats over other apps and stays fully interactive: choose Window > Mini Player, or use the noodlet’s own button.
- Noodlets can connect to Bluetooth Low Energy devices, such as heart rate monitors, sensors, lights and ESP32 boards. You allow it once per noodlet and choose the device from a list each time.
- Find and open your noodlets from Spotlight by name. Hidden noodlets and those made by Noodle Hub’s bots are left out.
- An Open Noodlet action for Shortcuts and Siri, so a noodlet can have its own keyboard shortcut.
- Right-click Applet in the Dock for your pinned and recent noodlets.
- A noodlet can keep running when you close its window, such as a music player or a timer. Open it again to bring the window back, or stop it from the library. Bots choose this per noodlet.
- Give a noodlet an app of its own: right-click it and choose Add to Applications. It opens from Spotlight, the Dock and the Applications folder with its own name and icon, and shares its data with Applet. Remove from Applications takes the app away and keeps the noodlet.
- Noodlets can have menus of their own in the Mac’s menu bar, with keyboard shortcuts, such as Playback in a player. They show while the noodlet is in front, in Applet and in its own app. Ask your bot to add them.
- A noodlet with its own row of tabs or buttons at the top can have the window’s close, minimise and zoom buttons lowered to line up with it, as in apps with a toolbar. Bots choose this per noodlet.
- Every noodlet has an icon, in the library, the menu bar, the Dock menu, Shortcuts and Spotlight: its symbol on a colour, or its first letter. Bots can choose the colour or include an icon of their own.

### Fixed

- Stopping a noodlet that is stuck ends it. It used to keep running unseen, using a processor core and its memory until you quit Applet.
- Keyboard shortcuts such as ⌘Q, ⌘W and ⌘M work while a noodlet’s window is in front. The noodlet kept them from the menus.
- A noodlet’s video opens in picture in picture. macOS kept Applet from the service that draws the floating window, so the film stuck in its own window instead.
- Buttons at the top of a noodlet with a hidden title bar take clicks over their whole height, not only below the strip that drags the window.
- A screenshot or preview of a noodlet waits for its latest changes to be drawn, as a recording does, so it no longer now and then leaves out what the noodlet draws with WebGL.

## [0.34.12] - 2026-12-27

### Fixed

- Noodlets can play a video in picture in picture, so a film player's mini player floats over other apps instead of failing.

## [0.34.11] - 2026-12-23

### Changed

- The library’s cards and search are now shared with Pion’s Applets window. Noodle Applet looks and works as before.

## [0.34.10] - 2026-12-18

### Fixed

- A bot’s noodlet can open from a link before it appears in the library, even when macOS cannot save a separate bookmark for it.

## [0.34.9] - 2026-12-14

### Fixed

- The preview in the background sheet redraws in the new appearance when the Mac switches between light and dark while the sheet is open.

## [0.34.8] - 2026-12-05

### Fixed

- Noodle Applet opens in each macOS account with Fast User Switching.

## [0.34.7] - 2026-11-30

### Changed

- Noodle Applet's launch lines in the Mac's log come under the category `lifecycle`, until now `Launch`.

## [0.34.6] - 2026-11-27

### Changed

- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.

## [0.34.5] - 2026-11-26

### Added

- License in the Help menu, between Help and the bug and feature links.

## [0.34.4] - 2026-11-19

### Changed

- The Cancel and Done buttons in the background and icon sheets take your accent colour instead of a fixed blue.

## [0.34.3] - 2026-11-15

### Added

- The Help menu has Report a Bug and Request a Feature, which open a new GitHub issue with Noodle Applet already chosen as the affected area.

## [0.34.2] - 2026-11-11

### Fixed

- After an update, Noodle Applet looks for the next one as soon as it opens instead of a day later. An old version updates in steps, through each version that moves your data on, so from now on those steps follow one another and end on the latest version.

## [0.34.1] - 2026-11-03

### Changed

- Check for Updates now sits right under About in the app menu, with a separator before Settings.

## [0.34.0] - 2026-11-02

### Added

- A noodlet can show videos and pages from sites it names, such as Vimeo players, inside its own window. YouTube videos play through embed.usenoodle.app, a small page that hosts YouTube's player. Other sites still stay out, and an embedded site can't use the noodlet's data, secrets, camera or microphone, or save files. Settings > Permissions lists the sites each noodlet embeds.

## [0.33.6] - 2026-10-31

### Fixed

- Buttons and other controls at the top of a noodlet’s custom title bar receive clicks instead of starting a window drag.

## [0.33.5] - 2026-10-28

### Fixed

- A noodlet watched from another device or being recorded no longer shows up as an empty window in Mission Control, ⌘` or the Window menu.

## [0.33.4] - 2026-10-27

### Added

- **Remove from Library** in a noodlet's right-click menu takes it out of the library and leaves its files where they are. What it saved is deleted; opening it again adds it back.

### Changed

- A noodlet a bot makes appears in the library once it opens in a window, not as soon as it is saved. Noodlets bots only test or record without a window, or keep in hidden folders, stay out of the library.

### Fixed

- Noodle Applet no longer looks through your bots' folders for noodlets at all, so busy bots no longer cost it processor time.

## [0.33.3] - 2026-10-27

### Fixed

- Noodle Applet no longer keeps a CPU core busy while your bots work. Their builds, checkouts and other files no longer make it look through every bot's folder again; it looks only in the folder of the bot that changed something where a noodlet can be.

## [0.33.2] - 2026-10-24

### Fixed

- Clicking back into a window no longer leaves it ignoring every click until you move it. When macOS didn't bring the app forward on the first click, the next click now goes through.
- Noodle Applet no longer uses a quarter of a CPU core while idle. It now looks for new and changed noodlets only when files in their folders change.

## [0.33.1] - 2026-10-22

### Fixed

- Noodle Applet no longer grows in memory after Settings was opened once: the closed Settings window kept updating out of sight for as long as the app ran.

## [0.33.0] - 2026-10-17

### Changed

- Recordings of noodlets play smoothly, even when the noodlet is out of sight or the Mac is busy. Each frame is now filmed one at a time, so moving things no longer stutter, jump or show the same frame twice. A noodlet that is slow to draw takes a little longer to record instead of losing frames.

### Fixed

- Closed sheets and Settings windows are freed, so the app no longer slows down the longer it runs.

## [0.32.2] - 2026-10-17

### Changed

- Tells Noodle and Noodle Hub about noodlets their bots opened and then left unused for 15 minutes, so each bot is asked to close its own. Noodlets you open are never reported.

## [0.32.1] - 2026-10-16

### Changed

- While a noodlet loads, its last step reads "Almost ready" instead of "Opening its page".

## [0.32.0] - 2026-10-15

### Changed

- The background picker offers 40 gradients in place of four, from pastels to neutrals, as a grid of round swatches. Gradients are no longer dimmed, so they show their true colours.
- Noodlets now fade into the wallpaper as they scroll beneath the toolbar, in place of the shaded band at the top of the window. Nothing fades while no noodlet is beneath it.

## [0.31.1] - 2026-10-14

### Fixed

- Opening a noodlet a bot is testing asks before closing the bot's test session, which it may still be using, instead of closing it without a word.

## [0.31.0] - 2026-10-13

### Changed

- A noodlet's files are packed for Noodle Hub in the background, so the Hub hears which version it is at once and Applet keeps responding while a large noodlet packs.

## [0.30.3] - 2026-10-12

### Fixed

- Clicking into a window from another app with the trackpad no longer leaves the window ignoring clicks for a while. The sidebar, buttons and everything else could stop responding until macOS gave up waiting for the first click to finish.

## [0.30.2] - 2026-10-12

### Fixed

- A sheet can no longer get stuck on screen after the window it belonged to has gone. Its buttons did nothing and only quitting removed it; such a sheet now closes on its own.

## [0.30.1] - 2026-10-12

### Fixed

- Settings and sheets no longer bounce when you scroll them while everything already fits; only content taller than the window scrolls.

## [0.30.0] - 2026-10-10

### Changed

- Sheets that change size hide their content while they resize, animate to the new size and fade the content back in, as Settings does, and never grow taller than the screen; taller content scrolls, with the scrollbar clear of the rounded corners.
- Settings never grows taller than the screen; a tall tab scrolls.
- Noodlet games can put Shift, Control and Alt on controller buttons, and let a button press a key the stick also uses, such as gas on a trigger while the stick steers.

### Fixed

- Sound in noodlets that play it through an audio worklet, as many web games do, now plays instead of failing to start.

## [0.29.0] - 2026-10-10

### Added

- Noodlets can be games exported for the web by engines such as Godot, Unity and Emscripten, including ones that run on several threads on macOS 27 and later, without repackaging. A noodlet's files now load like a website's, so its scripts can fetch them, import modules and stream WebAssembly.

### Changed

- A noodlet can download up to 1 GiB from the web in one request, up from 16 MiB, and a request may take up to 10 minutes, up from 2.
- Switching tabs in Settings hides the old tab while the window resizes, then fades in the new one once the window has its size, as in Safari.

## [0.28.0] - 2026-10-08

### Changed

- Noodlets made by Noodle Hub's bots are in their own space instead of under Hub in the sidebar. Switch with the Spaces menu: Personal (⌘1) for your own, Hub (⌘2) for the Hub's, where All, Recent, Pinned, Running, Hidden and the categories list only the Hub's noodlets, and People, after the categories, lists whose bots made them. The menu shows once a Hub bot has made a noodlet.

### Fixed

- Data left by noodlets deleted or moved outside the app is cleared in the background at launch, so Storage settings no longer list it as Removed Noodlet.

## [0.27.0] - 2026-10-08

### Added

- A noodlet that is still starting, or too busy to respond, says so in the top right corner of its window, and to anyone watching it live from a phone or another Mac.
- Noodle and Noodle Hub can tell a phone which noodlets are games, so Play shows them under Games before they are opened.

### Changed

- Noodle Hub has its own section in the sidebar, listing the people whose bots made noodlets, instead of a row under Categories. It shows only when there are such people.

### Fixed

- A large noodlet's window opens straight away. Before, nothing showed until all of its files had been read.
- A starting noodlet no longer shows a blank white page. Until its page first draws, the window shows its own background, or the frosted glass of a translucent noodlet.
- The Storage and Secrets settings no longer freeze the app with a large library. Storage shows the last sizes at once and measures again in the background.
- Storage settings count what noodlets save in their web pages, such as local storage, and list only noodlets that have saved something.

## [0.26.1] - 2026-10-05

### Fixed

- A noodlet a bot or a Hub's live view starts out of sight can no longer talk with speech synthesis, which went on being heard on the Mac although the noodlet was muted.

## [0.26.0] - 2026-10-05

### Changed

- A noodlet's preview is what a bot last presented. Opening a noodlet or taking a screenshot no longer replaces it, so it never shows a loading screen; bots are told to present once the noodlet shows something worth seeing.

## [0.25.0] - 2026-10-04

### Added

- A noodlet's controls can show a pad as a thumbstick: add `"stick": true` to it in `noodlet.json`. Bots are told when to use one.

### Changed

- Bots are told that a game's controls are for one player, so a two-player game no longer puts the second player's keys on the phone or on a controller's second stick.

## [0.24.1] - 2026-10-03

### Changed

- Bots are told that a game controller already plays a game's declared keys, and to declare keys for any game played with one, since Noodle on iPhone does not pass controllers to the Gamepad API.

## [0.24.0] - 2026-10-03

### Added

- Game controllers play noodlets: a connected controller presses the keys a noodlet declares for its controls while its window is in front.

## [0.23.0] - 2026-10-03

### Added

- A noodlet opened from a Noodle conversation can be annotated where it is: press Noodle's Annotate Region shortcut in its window to mark a region, or its Add Annotation shortcut to quote the selected text, then add a comment, and it goes into that conversation's message. Needs the matching Noodle.

### Removed

- The `noodlet` command. Bots use Noodle Applet through the applet tool in Noodle and Noodle Hub, and Applet accepts requests only from those apps.

## [0.22.0] - 2026-10-02

### Added

- Noodlets can save and open files the standard web way: a download link, including one to a file the page makes itself, asks where to save it, and a file field opens the file picker. On iPhone, a download goes to the Files picker.
- Web links in a noodlet, including ones that open a new window, open in the browser instead of doing nothing.
- `noodle.storage.list()` names what a noodlet has stored, and `noodle.data.list(prefix)` lists its data files with their size and when they changed.

### Changed

- `noodle.data` keeps any kind of file, not only text: `write(path, data)` takes a string, Blob, ArrayBuffer or typed array, and `read(path)` returns a Blob. Each file can be up to 16 MiB. It replaces `readText` and `writeText`.

### Removed

- `noodle.files.openText()` and `saveText()`. A noodlet opens and saves the person's files with a standard file field and download link instead.

## [0.21.0] - 2026-10-01

### Changed

- Retire the clean-up of noodlet copies from before 0.12.0 and of Swift noodlet builds from before 0.19.0. Updates already pass through both releases.
- Any noodlet reaches the internet; `network` in noodlet.json is no longer needed. Reaching this Mac or devices on the local network, such as a TV, is the `local-network` permission, asked once like the camera and listed in Settings > Permissions. A noodlet that reached the local network with `network` declares `local-network` instead.

### Fixed

- A noodlet sent to a Noodle Hub device includes only the files inside it: a folder swapped for a link while it is read is refused, and its data and secrets are those of the noodlet that was checked.

## [0.20.0] - 2026-10-01

### Added

- Noodlets can run on the phones and Macs of people using a bot through Noodle Hub. Their data and secrets are kept by Noodle Applet on the Hub's Mac, the same wherever the noodlet runs.
- Optional manifest hints `layout` (desktop, phone or adaptive) and `runs` (device or hub) say how a noodlet is laid out and where it works best when opened from another device. A noodlet that declares a permission always runs on the device it is opened on.
- `noodle.features` lists what a noodlet's page can use where it runs, such as files or window.
- Optional manifest `display` (browser, standalone or fullscreen) says whether a noodlet is a web page or an app that fits its view, without page scrolling, zoom or text selection; `orientation` (any, portrait or landscape) holds a phone one way while it is open; and `backgroundColor` shows until the page paints.
- Optional manifest `theme` (system, light or dark) fixes the look a noodlet's page sees, wherever it runs; without it the page follows the device's appearance.

### Fixed

- Noodle Applet starts on a Mac account with a long user name, instead of failing because the connection path is too long. Update Noodle as well.
- A noodlet can lock the pointer, as a game that turns with the mouse does, instead of leaving the Mac's pointer free beside its own. Escape releases it.
- A game watched from another device no longer turns choppy after a minute or two, or stalls once the Mac's display sleeps.
- Recordings keep a noodlet's music when it was already playing before recording started, as a game's usually is.

## [0.19.0] - 2026-09-30

### Changed

- Noodlets are no longer limited to 20 MB or 512 files, and hidden files and folders such as `.git` are no longer counted as part of them. Opening a noodlet no longer reads all its files.

### Removed

- `noodlet convert`. To move a noodlet between Applet and Applet Dev, copy its folder under the other extension.
- Noodlets written in Swift, with `noodlet typecheck` and the Orbital playground example, which leaves your library unless you changed it. One you already have no longer opens; rewrite it in HTML. Applet no longer needs Xcode or the Command Line Tools, and frees the space it used to build and run them.

## [0.18.0] - 2026-09-30

### Changed

- Let a live viewer that fell behind pick up again from a small picture built on what it has shown, instead of a full new picture about 40 times larger. Update Noodle, Noodle for iPhone and Noodle Hub as well.

### Fixed

- Requests beyond the few Applet answers at once wait their turn instead of being dropped unanswered, which bots and Noodle saw as failures.

## [0.17.1] - 2026-09-29

### Fixed

- Recordings no longer freeze for about a tenth of a second every two seconds. Applet looked through every bot's folder for new noodlets on the thread that captures the video; it now looks elsewhere.

## [0.17.0] - 2026-09-29

### Changed

- Send sharper live video when a noodlet cannot be captured at full speed, using the whole rate the viewer's connection takes. It used to go at about a third of it.
- Stop live video from stuttering every two seconds on a slow connection: a key frame goes only to a viewer that needs one. Update Noodle and Noodle for iPhone as well, so their live views ask for one when they cannot go on.
- Record noodlets at twice the bit rate, so fast motion such as rain in a game stays sharp instead of turning blocky. Recordings are about twice as large, still capped at 12 Mbps.

### Fixed

- Recordings of HTML noodlets running in the background no longer come out choppy. A page nobody could see got about one frame a second, so the video showed the same picture for a second at a time; it now draws at full speed while recorded.

## [0.16.0] - 2026-09-29

### Added

- Games can list the keys they use in their manifest. People watching on iPhone or iPad then get a controller instead of the keyboard, and holding a button holds the key.

### Fixed

- Pressing Escape in an HTML noodlet no longer makes the Mac beep, on screen or while someone plays it from a phone.
- Playing a noodlet from a phone no longer affects the Mac. Its keys went to whichever window was active, so they changed the library's selection, opened the emoji picker and beeped; they now go only to the game.
- Swift noodlets played from a phone get held keys as they go down and come up, with the key codes a keyboard sends, take typing as keys when no text field is focused, and no longer make the Mac beep.
- Closing a game no longer leaves its sound playing until you quit Applet. The menu bar kept the closed noodlet running out of sight; a stopped noodlet's page now always ends.

## [0.15.0] - 2026-09-29

### Added

- A Running section in the sidebar lists every noodlet that is up, including ones running out of sight for your bots. Control-click one and choose Stop to end it.

### Fixed

- Closing a noodlet that someone was watching or using from another device now really unloads it. Its page stayed in memory, and viewers were left on a frozen picture instead of seeing the view end.
- A bot updating a noodlet you had closed no longer brings it back as a window with sound. It restarts out of sight and muted; only a noodlet still open on your screen is replaced in place.
- Playing an HTML noodlet with the keyboard no longer makes the Mac beep. Games that read the arrow keys beeped on every press.

## [0.14.0] - 2026-09-29

### Added

- A noodlet can draw its own window buttons. With `"titlebar": "none"` in its `noodlet.json` the native close, minimise and zoom buttons are hidden, and its own buttons call `noodle.window` in HTML or `NoodletContext.window` in Swift to close, minimise, zoom or go full screen.
- A noodlet that draws its own window buttons can choose its window's corners: `"cornerRadius": 0` in its `noodlet.json` makes them square, and a larger number rounds them by that much instead of the standard Mac shape.

### Fixed

- A noodlet watched from your iPhone while its window is closed on the Mac keeps running as if seen. Games, such as ones drawn on a canvas, showed only their background because they paused themselves as hidden.

## [0.13.0] - 2026-09-28

### Changed

- Hub is now the first category in the sidebar instead of a section of its own, and lists the people on Noodle Hub beneath it. Choose someone to see only the noodlets their bots made. Needs the latest Noodle Hub.
- The app icon uses Apple's system blue, the same flat blue as the other Noodle apps.

### Security

- A native noodlet reaches the network only when its `noodlet.json` sets `"network": true`, as a web noodlet already did, and then only internet addresses, not other programs on this Mac. Native noodlets that fetch without it stop connecting until the flag is added.
- A native noodlet reads the clipboard only when you opened it. One an agent started out of sight cannot.
- Native noodlets reach only the system services and graphics drivers their frameworks need, instead of all of them.

### Fixed

- Native noodlets can use the on-device Apple Intelligence model again. It reported that the model was not ready.
- Applet no longer crashes on launch while it deletes what a noodlet that is gone had saved, as it could right after updating.

## [0.12.0] - 2026-09-28

### Changed

- Watching the noodlet live from Noodle Hub runs at up to 60 frames a second instead of 30, costs this Mac less for each frame and, while the picture stays still, sends nothing and checks it only a few times a second, so the picture keeps up better.
- A native noodlet watched live hands over each frame about twice as fast, without making a picture file of it first, so what you click shows sooner. Its screenshots are quicker too.
- Noodlets your bots make, in Noodle or on Noodle Hub on this Mac, stay in the bot's own folder. Applet finds them there and runs them where they are, instead of keeping its own copy. The copies it kept before are deleted when Applet updates; what a noodlet saved, its permissions and its links move to the bot's own noodlet.
- Settings > Permissions and Storage show where each noodlet lives, so noodlets with the same name can be told apart.
- Noodlets made by Noodle Hub's bots are listed under Hub in the sidebar, not in All, Recent, the categories or the menu bar's recent list.
- Applet follows the system's light or dark appearance instead of always being dark.
- Move to Trash and Remove no longer end in an ellipsis, since they only ask to confirm.
- Check for Updates, in the app menu and Settings > Update, no longer ends in an ellipsis.
- Only you bring a noodlet to the front, by opening it. Agents working on noodlets can no longer show a window, from Noodle or the `noodlet` command.
- When an agent updates a noodlet you have open, the new version replaces the old one in the same spot, with no gap. It takes the keyboard only if you were using the noodlet.
- Buttons that only open System Settings or a web page no longer end in “…”; “…” is kept for commands that ask for something before they act.

### Security

- A bot on Noodle Hub reaches only its own noodlets and those shared with its conversations. Before, it could list and use every noodlet on the Hub's Mac, other people's included.

### Fixed

- Clicking a button in a native noodlet you are watching live from Noodle Hub now presses it. Before, buttons and other tappable parts ignored clicks while the noodlet's window was not on screen.

## [0.11.1] - 2026-09-27

### Fixed

- Lighten live video when Noodle Hub says the viewer's connection is slow, so the view keeps up instead of stuttering.
- Live video keeps a steady frame rate, and the app stays responsive while someone watches. Encoding each frame no longer holds up the app.
- A noodlet watched live from another device draws everything it shows, even when it was never opened on this Mac. Before, anything it drew frame by frame stayed blank until someone opened it here. It stays out of sight on this Mac while it is watched.

## [0.11.0] - 2026-09-26

### Added

- Let Noodle Hub run its bots' noodlets and show a running noodlet live to a person, taking their clicks, typing and scrolling.

### Changed

- A request from a newer Noodle or Noodle Hub that this version cannot read says to update Noodle Applet, instead of that the data could not be read.
- Stream live views to Noodle Hub as video, pushing each picture as soon as it is ready, at the size of the viewer's window, and skipping old pictures for a viewer that falls behind. While someone watches a noodlet, bots cannot use it until they close the view.

### Fixed

- Opening the app again brings the copy already running to the front instead of starting a second one on the same data, however it is started.

## [0.10.0] - 2026-09-25

### Added

- Move a noodlet to the Trash from the library's context menu. Its saved data, secrets and permissions are deleted with it.
- Browse noodlets by category. A noodlet can declare one category in `noodlet.json` (games, productivity, utilities, developer, data, creativity, media, writing, learning or lifestyle), and the library sidebar gains a collapsible Categories section listing only the categories that hold a visible noodlet.

### Changed

- Keep a fixed-size noodlet's shape on a TV. **Play On** used to stretch a noodlet made at a fixed size, such as a game, across the whole screen. It now keeps its own size, scaled up as far as it fits and centred on black, stays sharp and keeps keyboard focus. A resizable noodlet still fills the screen.

### Fixed

- Keep every card in a library row the same height. A long noodlet title now stays on one line and shows in full on hover, instead of wrapping and making its card taller than the rest.

## [0.9.0] - 2026-09-24

### Added

- Record a noodlet with its sound. `record` now adds what the noodlet plays to the MP4 as an AAC soundtrack, including while it runs muted in the background or headless, so the Mac stays quiet. HTML pages are heard through Web Audio and their own media elements. Swift noodlets play through the new `NoodletContext.audioEngine`, which also runs silently out of sight, where other audio APIs cannot start.
- Hide a noodlet from the library's context menu. Hidden noodlets move to a new Hidden tab and no longer appear in All, Recent, Pinned or the menu bar; Unhide brings them back with their pin.
- Show a noodlet's package in Finder from the File menu while its window is in front.
- Play a noodlet on a TV. **Play On** in the File menu and the library's context menu takes an HTML or Swift noodlet full screen on another display, including an Apple TV or AirPlay TV added as a separate display; **Add TV or Display…** opens Displays settings to add one, and **Bring Back to This Mac** returns the window as it was.

## [0.8.2] - 2026-09-24

### Fixed

- Keep every card in the library inside its own column. A noodlet whose preview image is wider than it is tall stretched its card past the grid, so it covered the card beside it.
- Keep a noodlet quiet while it is out of sight. A noodlet a bot runs in the background or headless no longer plays sound on the Mac: HTML pages are muted until they are shown and muted again when they are hidden, and a Swift noodlet started outside the foreground runs without audio output. A noodlet granted the microphone keeps its audio.
- Open a noodlet in the foreground when it is clicked, whatever the bot left running. A background page is shown and unmuted; a Swift noodlet or a headless test session, which cannot gain sound or normal data after it launched, is closed and started again in the foreground.

## [0.8.1] - 2026-09-22

### Fixed

- Record a noodlet at 30 fps, evenly. Capture used to pause a fixed interval after each frame, so the time the screenshot itself took came off the frame rate: recordings ran at about ten uneven frames a second and looked choppy. A noodlet that cannot be captured that fast now holds each frame for a whole number of frames instead of drifting.

## [0.8.0] - 2026-09-21

### Added

- Check for updates when Noodle's Settings > Companions asks: its Update action opens Applet and starts the check.

## [0.7.0] - 2026-09-21

### Changed

- Rename the Settings > Update button to Install Update… once a newer version is found. The app menu keeps Check for Updates….
- Keep development-only diagnostics out of the released app. Release packaging now verifies that none are present.

## [0.6.0] - 2026-09-20

### Security

- Confine native Swift noodlets to their own files. They compile and run under a deny-by-default sandbox that reaches only their package, data directory and a private home directory, so a noodlet can no longer read other noodlets, Applet's storage, its Keychain secrets or anything else on the Mac. A new `NoodletHost.xpc` service applies it, because App Sandbox refuses nested sandboxes.

### Added

- Add `NoodletContext.files.open()` and `files.save(_:suggestedName:)` for native noodlets. Applet shows the dialog and copies only the chosen file into or out of the noodlet's data directory. `NSOpenPanel` and `NSSavePanel` no longer work inside native noodlets.

- Let noodlets use the microphone, camera, speech recognition and screen recording. A noodlet declares `"permissions": ["microphone", "camera", "speech-recognition", "screen-capture"]` in its manifest; Applet asks once per noodlet before it starts, then macOS asks for Noodle Applet. Adds the audio input and camera sandbox entitlements. A new screen recording grant applies after Applet restarts.
- Give noodlets a place for API keys and tokens. `noodle.secrets` in HTML and `NoodletContext.secrets` in Swift keep values in Applet's Keychain, separately for each noodlet. Settings > Secrets lists their names and removes them.
- Show what each noodlet has saved, and remove it, in Settings > Storage.
- Let HTML noodlets that declare `screen-capture` share the screen with `getDisplayMedia`. macOS shows its own picker.
- Report each permission a noodlet declares as `granted`, `denied` or `not-requested` in `info`, `status` and `open`, and list and remove what each noodlet was allowed in Settings > Permissions.
- Add `noodlet typecheck --path FILE_OR_FOLDER` to check any Swift sources and return compiler diagnostics, without a noodlet manifest, import or session.
- Report why a failed session stopped in a new `failure` field on `status` and other session responses.

### Fixed

- Compile Swift noodlets that use `@State`, `@Observable`, `@Entry` and other macros. The toolchain's macro plugins are now found when Xcode is installed; Command Line Tools alone do not include SwiftUI's macros, and a failed build says so.
- Run Swift noodlets that use `.task`, `if #available` or other back-deployed APIs instead of exiting at startup with a missing `__isPlatformVersionAtLeast` symbol.
- Report the first line a Swift noodlet wrote to standard error when it exits during startup or fails later, instead of only an exit status.
- Stop reporting a capture warning from Applet's own runtime in every Swift noodlet's build log.
- Open noodlets from the library in Noodle Applet Dev instead of failing with "The caller belongs to a different Applet environment."

## [0.5.0] - 2026-09-19

### Added

- Show when a newer version is available in Settings > Update, and badge the Update tab on macOS 26 and later. The app asks its updater when Settings opens, without offering the update; versions you chose to skip are not announced.
- Choose a macOS system wallpaper as the background. Choose Background opens a System Wallpapers dialog showing thumbnails of the wallpapers already on this Mac, including dynamic ones, macOS's bundled video wallpapers and downloaded aerials, which play as animated backgrounds; clicking one chooses it. Wallpapers that System Settings has not downloaded are left out, and a Wallpaper Settings link opens System Settings to download more; the dialog refreshes on return. Reading downloaded wallpapers adds read-only sandbox exceptions for macOS's downloaded-wallpaper and aerials folders.

### Changed

- Move the Open Noodlet button into the sidebar's toolbar, after the sidebar toggle, on macOS 26 and later; it returns to the main toolbar while the sidebar is hidden. It now uses the suite's plus icon.
- Start Create Image from the still image being previewed, however it was chosen, instead of only from Photos and generated images.
- Explain that an iCloud photo may need downloading when Photos cannot provide the chosen background.

### Fixed

- Stay out of the Dock and app switcher when Show in Dock is off; opening a window or a request from Noodle no longer brings the Dock icon back.
- Build with the selected Xcode SDK recorded in the app, so builds made with Xcode 27 keep the current macOS appearance instead of falling back to the legacy one.

## [0.4.0] - 2026-09-18

### Fixed

- Require a focus click before interacting with inactive library and noodlet windows, sharing the same behavior for HTML and native Swift noodlets.

### Added

- Ship a signed, notarized DMG alongside the ZIP, with large app and Applications icons and a drag-to-install layout.

- Add Show in Dock alongside Show in Menu Bar, use the app’s symbol in the menu bar, and make Settings available from its menu. Dock visibility defaults to on and menu bar visibility to off.
- Add a standalone symbol SVG and automatically compose the full icon SVG, PNG sizes and packaged macOS icon on every build.

## [0.3.1] - 2026-09-17

### Fixed

- Shorten the library's top shadow and content fade to keep items near the toolbar clearer.

## [0.3.0] - 2026-09-17

### Changed

- Rename development apps, documents and links to Dev while keeping existing development packages and saved links readable.

### Added

- Add an isolated Noodle Applet Dev build with its own library, saved data, connection group, CLI and preview extension, using only `.noodlet-dev` documents and `noodlet-dev://` links.
- Add `noodlet convert --path SOURCE --output NEW_DOCUMENT` to copy documents explicitly between environments without overwriting existing files.

### Fixed

- Default development builds and Runbar launches to Applet Dev; reject cross-environment connections and links, and keep production file associations exclusive to production.
- Reduce idle library CPU usage by looking up known package paths before resolving bookmarks, caching library entry identifiers, and redrawing only when library details or previews change.

## [0.2.1] - 2026-09-16

### Fixed

- Remove development-only Metal toolchain framework search paths from packaged apps.
- Suppress settings scrollbar flashes during tab changes and dynamic window resizing on macOS 27, restoring indicators after the layout settles.

### Added

- Drop images, videos, and direct web media links onto the library background preview using the same importer and drop target as Noodle and Computer.

## [0.2.0] - 2026-09-14

### Fixed

- Correct the update documentation to use the existing Applet download channel.

- Preserve saved session identity, state and available mode metadata when inspection or other live operations target an archived session. Return `session-not-running` and keep status/log access available after Applet restarts.

- Resolve package links to active sessions before historical sessions, choose the newest stopped session consistently, and preserve session identity and mode in failed-operation responses. Allow explicit session targeting constrained to the authorized package.

### Added

- Report session mode, data scope, view availability, and HTML visibility/animation observations. Add opt-in headless HTML test clocks and bounded `step --frames` for synthetic offscreen RAF rendering without changing normal game visibility or user data.

### Changed

- Publish `Noodle-Applet-arm64.zip` and its checksum under stable filenames so download links follow the current release.

## [0.1.0] - 2026-09-13

### Fixed

- Keep noodlet CLI request publication inside its workspace mailbox, and permit broker calls when the bot sandbox denies process signaling; a denied liveness probe does not mean Noodle has stopped.

- Handle background preview and CLI launches through a dedicated URL, including sandboxed launches that discard command-line arguments. Keep the catalogue closed and existing creation windows visible; opening Applet directly still shows the library.

- Show the library when opening Noodle Applet directly; file and noodlet-link launches open only the requested creation without restoring the catalogue.

- Document that clicking a noodlet attachment opens its live Applet window; attaching alone keeps it closed.

- Reopen the library when the app is opened after a quiet agent launch.

- Support CSS `--noodle-app-region: drag` and `no-drag` regions without stealing interaction from controls.
- Keep hidden title bars draggable with a native drag region above HTML and Swift content.

### Changed

- Use the Noodle icon family, shorten the library filter to All, put Computer's animated search on the right, remove redundant package labels, and simplify the menu bar popup.
- Remember opened external packages once and prune deleted packages, pins, and recents.
- Make the bundled Focus timer a responsive floating translucent macOS utility, upgrading only untouched example files.

- Match Noodle Computer's native sidebar, toolbar search, tabbed General and Update settings, application menu, and repository Help. Remove the library's decorative headings and footer; move menu bar preferences into Settings and remove the manual folder-watching controls.

### Added

- Customize the library’s single background from Settings → General, with the same presets, images, Photos, generated images, and animated wallpapers as Noodle and Noodle Computer.
- Fade library cards beneath the toolbar over the same softly shaded wallpaper used in Noodle conversations, leaving sidebar content untouched.

- Register persistent noodlet IDs, handle `noodlet://UUID` links, and expose `info` for resolving a creation without running it. Keep IDs across source updates and tracked moves; give independent copies their own IDs.
- Add Open Library to the File menu.

- Render `.noodlet` documents in Finder Quick Look: HTML content and captured or authored Swift previews.
- Support native HTTP(S) fetch without browser CORS, with binary bodies/responses, cancellation, bounded transfers, and per-noodlet network control.
- Configure standard, floating, or Quick Look-style preview windows, native translucent or transparent backgrounds, initial/minimum/maximum dimensions, resizing, and optional frame restoration in the manifest.

- Introduce Noodle Applet, a separate macOS companion with a visual library of folder-backed `.noodlet` documents, automatic discovery, pins, recents, and optional menu bar access.
- Run HTML creations in WebKit with persistent storage and user-selected text file access. Run native Swift views through the installed Apple toolchain in a separate process.
- Add an authenticated CLI for package validation, build diagnostics, single-instance sessions, inspection, interaction, JavaScript evaluation, PNG captures, silent MP4 recordings, and termination.
- Preserve logs and data across source updates; use a separate test data directory for headless runs. Include Focus, Colour Field, and Orbital Playground examples.
- Add Computer-compatible Sparkle updates and CI release preparation, signing, notarization, verification, publication, and recovery through a separate Applet update channel.
